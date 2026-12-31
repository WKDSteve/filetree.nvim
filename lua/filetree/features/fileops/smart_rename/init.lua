---@module 'filetree.features.fileops.smart_rename'
--- LSP-aware single-node rename with will/did rename notifications.
---
--- Renames the current node and notifies all attached LSP servers via the
--- workspace/willRenameFiles → (file move) → workspace/didRenameFiles
--- protocol sequence so that servers can update cross-file references.
---
--- When a server answers with an error or not in time, nothing is changed and
--- the user is asked once whether to rename anyway. When a server's edit cannot
--- be applied, nothing further is changed and the user is asked whether to
--- rename the file only, unless they said "anyway" before (see `do_rename`).
---
--- Falls back gracefully when no LSP servers support file renames. Everything
--- an LSP client did *not* rewrite — markdown links always, plus require()/
--- import statements whenever no workspace edit was applied (which, for Lua,
--- is always: lua_ls never advertises the capability) — is handled by the
--- reference engine, `filetree.refs`, which also owns the chooser and the
--- undoable rewrite. Open Neovim buffers pointing at the old path are
--- repointed, and the safety feature gets its pre-rename backup.
---
--- Config:
---   enabled     boolean
---   keymap      string?   Key inside tree (default "r").
---   use_safety  boolean   Create safety backup before rename (default true).
---   dry_run     boolean   Log without executing (default false).
---   cursor      string    Prompt cursor: "before_ext" (before the last extension, default) or "end".
---
--- Reference handling is configured centrally under `refs` (see
--- `filetree.refs.DEFAULTS`), not per feature.
---
--- Commands (via :Filetree dispatcher):
---   :Filetree smartrename

local notify = require("filetree.util.notify").create("[filetree.smart_rename]")

local confirm_choice = require("filetree.util.confirm_choice")
-- Case-insensitive-FS guard: on Windows/macOS a case-only rename
-- (`Telemetry` → `TELEMETRY`) makes `isdirectory(new_path)` report a bogus
-- collision, because the OS folds the new spelling onto the existing entry.
local case_clash = require("filetree.util.case_clash")
local conflict = require("filetree.util.conflict")
local hooks = require("filetree.util.hooks")
local path = require("filetree.util.path")
local workspace_edit = require("filetree.util.workspace_edit")
local buffer = require("filetree.util.buffer")
-- Cross-file references (markdown links, require()/import statements) are the
-- reference engine's job, not this feature's: it owns the scan, the chooser
-- and the undoable rewrite for every provider at once.
local refs = require("filetree.refs")

-- The one way this plugin moves a path: retries the transient Windows sharing
-- errors (EPERM/EACCES/EBUSY) that a raw uv.fs_rename surfaces as a hard
-- failure, releasing neo-tree's watcher on the source between attempts, and
-- falls back to a copy+delete across drive letters. See filetree.util.mutate.
local mutate = require("filetree.util.mutate")
local bind = require("filetree.util.bind")

local M = {}

---@type FiletreeSmartRenameConfig
local DEFAULTS = {
  enabled = false,
  keymap = "r",
  use_safety = true,
  dry_run = false,
  cursor = "before_ext",
}

---@type FiletreeSmartRenameConfig
local _cfg = vim.deepcopy(DEFAULTS)

---Option schema (see `filetree.config.schema`): exactly what
---`features.smart_rename` accepts. Keep it in step with the keys this module reads;
---`TESTS/config_schema.lua` fails when it drifts.
---@type FiletreeSchema
M.SCHEMA = {
  keymap = "keymap",
  use_safety = "boolean",
  dry_run = "boolean",
  cursor = { "string", enum = { "before_ext", "end" } },
  -- Deprecated, migrated by config/init.lua's apply_legacy_refs().
  update_references = "boolean",
  check_markdown_refs = "boolean",
  refs_picker_prefer = { "string", enum = { "auto", "telescope", "fzf-lua", "quickfix" } },
}

---@type FiletreeAdapter?
local _adapter = nil

---How long a rename waits for the language servers (ms). One that hangs or was stopped never answers:
---after this time the user is asked whether to rename without it.
M.LSP_TIMEOUT_MS = 10000

-- ── LSP helpers ───────────────────────────────────────────────────────────────

---@internal
local function make_rename_files_params(old_uri, new_uri)
  return { files = { { oldUri = old_uri, newUri = new_uri } } }
end

---@internal
local function uri(fname)
  return require("lib.nvim.uri").from_fname(fname)
end

---@class Filetree.SmartRename.Edit
---@field edit table  The `WorkspaceEdit`.
---@field encoding string
---@field server string  The name of the client.

---@internal
---Send willRenameFiles to all supporting clients. Hands over the edits to apply, one per client that
---sent one, each with that client's offset encoding: the columns of an edit mean nothing without it,
---and two servers' edits (both lists of changes) cannot be merged key by key.
---@param old_path string
---@param new_path string
---@param cb fun(edits: Filetree.SmartRename.Edit[], problems: string[])  `problems`: one line per server
---  that answered with an error or not in time, so that the references it knows of would stay old.
local function lsp_will_rename(old_path, new_path, cb)
  local params = make_rename_files_params(uri(old_path), uri(new_path))
  local clients = {}
  for _, client in pairs(vim.lsp.get_clients()) do
    local cap =
      vim.tbl_get(client, "server_capabilities", "workspace", "fileOperations", "willRename")
    if cap then clients[#clients + 1] = client end
  end

  if #clients == 0 then
    cb({}, {})
    return
  end

  local pending = #clients
  local waiting = {} ---@type table<integer, boolean>  by the index in `clients`
  local edits, problems = {}, {}
  local answered = false
  local function finish()
    if answered then return end
    answered = true
    cb(edits, problems)
  end
  for i, client in ipairs(clients) do
    waiting[i] = true
    local function one_done()
      waiting[i] = nil
      pending = pending - 1
      if pending == 0 then finish() end
    end
    local sent = client:request("workspace/willRenameFiles", params, function(err, result)
      if answered then return end
      if err then
        local why = tostring(type(err) == "table" and err.message or err)
        problems[#problems + 1] = ("%s refused to update the references: %s"):format(
          client.name or "?",
          why:match("^[^\r\n]*") -- some servers send a stack trace along
        )
      elseif type(result) == "table" and next(result) ~= nil then
        edits[#edits + 1] = {
          edit = result,
          encoding = client.offset_encoding or "utf-16",
          server = client.name or "?",
        }
      end
      one_done()
    end)
    -- a server that is shutting down takes no request and will not answer
    if not sent then one_done() end
  end
  if answered then return end
  vim.defer_fn(function()
    if answered then return end
    for i, client in ipairs(clients) do
      if waiting[i] then
        problems[#problems + 1] = ("%s did not answer in time"):format(client.name or "?")
      end
    end
    finish()
  end, M.LSP_TIMEOUT_MS)
end

---@internal
local function lsp_did_rename(old_path, new_path)
  local params = make_rename_files_params(uri(old_path), uri(new_path))
  for _, client in pairs(vim.lsp.get_clients()) do
    local cap =
      vim.tbl_get(client, "server_capabilities", "workspace", "fileOperations", "didRename")
    if cap then client:notify("workspace/didRenameFiles", params) end
  end
end

-- Buffer update: filetree.util.buffer.follow() (shared with copy_move and
-- rename_batch, which have the exact same "file moved on disk, repoint any
-- open buffer" need), with what plan_relocate() found before the move.

-- ── Core rename ───────────────────────────────────────────────────────────────

---@internal
---Apply the edits of the servers one after the other and stop at the first that fails: what comes
---after it would only change more files for a rename that may not happen.
---@param edits Filetree.SmartRename.Edit[]
---@return string? problem  Which server failed, and why.
---@return string[] changed  Every file changed by now, also by the servers before it.
local function apply_edits(edits)
  local changed = {}
  for _, e in ipairs(edits) do
    local err, files = workspace_edit.apply(e.edit, e.encoding)
    for _, file in ipairs(files) do
      if not vim.list_contains(changed, file) then changed[#changed + 1] = file end
    end
    if err then return ("%s could not update the references: %s"):format(e.server, err), changed end
  end
  return nil, changed
end

---Files the question names; the message before it names all of them.
local ASK_FILES = 5

---@internal
---@param files string[]
---@param max integer?
---@return string  One line per file, with a line of its own in front; "" for none.
local function changed_list(files, max)
  if #files == 0 then return "" end
  local lines = { "\nAlready changed (they stay so):" }
  for i, file in ipairs(files) do
    if max and i > max then
      lines[#lines + 1] = ("  ... and %d more"):format(#files - max)
      break
    end
    local buf = buffer.find_by_path(file)
    local unsaved = buf ~= -1 and vim.bo[buf].modified
    lines[#lines + 1] = "  " .. path.relative(file) .. (unsaved and " (not saved)" or "")
  end
  return table.concat(lines, "\n")
end

local FILE_ONLY = "Rename the file only"
local ANYWAY = "Rename anyway"

---@internal
---@param old_path string
---@param new_path string
---@param scan_result FiletreeRefScanResult|nil  References captured BEFORE the
---  rename (via `refs.prefetch`), so every link style resolved against the old
---  location.
---@param overwrite boolean  The user agreed to replace what lies at `new_path`.
---@param done fun(err: string?)  Called once: nil when the file is renamed.
---@param asked table?  `conflict.identity` of `new_path` when the user was asked; only that is replaced.
local function do_rename(old_path, new_path, scan_result, overwrite, done, asked)
  if _cfg.dry_run then
    notify.info(
      string.format(
        "[dry-run] %s → %s",
        vim.fn.fnamemodify(old_path, ":t"),
        vim.fn.fnamemodify(new_path, ":t")
      )
    )
    return done(nil)
  end

  -- before the servers change anything
  local _, reason = buffer.moved_buffers()
  if reason then
    notify.error("Rename " .. reason)
    return done("Rename " .. reason)
  end

  -- Safety backup
  if _cfg.use_safety then
    local ok_s, safety = require("filetree.features").load("safety")
    if ok_s and safety then pcall(safety.before_move, old_path, new_path) end
  end

  -- A server may take its time, and so may the user before a question. What came to lie there meanwhile,
  -- or is not what "Overwrite" was asked about any more, is not replaced.
  local function taken()
    if not conflict.exists(new_path) or case_clash.is_alias(old_path, new_path) then
      return false
    end
    if overwrite and conflict.unchanged(new_path, asked) then return false end
    local msg = (
      overwrite and "Rename failed: the target is not what the question was about any more: "
      or "Rename failed: the target exists by now: "
    ) .. path.relative(new_path)
    notify.error(msg)
    done(msg)
    return true
  end

  ---@param lsp_handled boolean  The servers have rewritten their references.
  local function move(lsp_handled)
    -- Synchronous rather than an async uv.fs_rename callback: we are already on
    -- the main loop here (the un-scheduled workspace edit before it depends
    -- on that), which is exactly what the retry backoff's vim.wait needs — so
    -- the post-rename work runs inline instead of hopping through vim.schedule.
    hooks.emit("before_move", { src = old_path, dst = new_path })
    local open = buffer.plan_relocate(old_path, new_path)
    local ok, err = mutate.move(old_path, new_path)
    hooks.emit("after_move", { src = old_path, dst = new_path, ok = ok == true })
    if not ok then
      -- EBUSY: name the holder (own cwd, or process name and PID) instead of a bare errno
      require("filetree.util.lock_hint").explain(err, old_path, function(msg)
        notify.error("Rename failed: " .. msg)
        done("Rename failed: " .. msg)
      end)
      return
    end

    -- Notify LSP servers
    lsp_did_rename(old_path, new_path)

    -- Update open buffers
    buffer.follow(open)

    local function finish()
      require("filetree.util.changed").refresh(_adapter)
      notify.info(
        string.format(
          "%s → %s",
          vim.fn.fnamemodify(old_path, ":t"),
          vim.fn.fnamemodify(new_path, ":t")
        )
      )
      done(nil)
    end

    -- Everything that pointed at the old path: markdown links, require()s,
    -- imports. `lsp_handled` lets the engine skip the code providers whose
    -- language server already rewrote them (`refs.prefer_lsp`), while markdown
    -- and Lua — which never get an LSP edit here — still run. `finish` (tree
    -- refresh + notify) waits for the apply to actually land -- own_links,
    -- when enabled, is never fully synchronous.
    if scan_result then
      refs.handle_result(scan_result, { [old_path] = new_path }, {
        op = "rename",
        lsp_handled = lsp_handled,
      }, finish)
    else
      finish()
    end
  end

  ---Say why the file is not renamed, and ask whether to do it nevertheless. Without a UI nobody can
  ---answer, and it stays.
  ---@param problem string
  ---@param changed string[]  Files the servers have changed by now.
  ---@param question string
  ---@param yes string  The button that goes on.
  ---@param go fun()
  local function ask(problem, changed, question, yes, go)
    local msg = ("%s is not renamed: %s"):format(vim.fn.fnamemodify(old_path, ":t"), problem)
      .. changed_list(changed)
    notify.error(msg)
    if #vim.api.nvim_list_uis() == 0 then return done(msg) end
    -- "Cancel" first: the answer of a stray <CR>, in the kit and in a plain vim.ui.select
    confirm_choice(
      ("%s\n%s\n%s"):format(problem, changed_list(changed, ASK_FILES), question),
      { "Cancel", yes },
      function(choice)
        if choice ~= yes then return done(msg) end
        if not taken() then go() end
      end,
      { unprompted = true, default = 1 }
    )
  end

  ---Apply the servers' edits (reference updates), then move.
  ---@param edits Filetree.SmartRename.Edit[]
  ---@param anyway boolean  The user has agreed to references that stay as they are: no second question.
  local function apply_and_move(edits, anyway)
    local problem, changed = apply_edits(edits)
    if not problem then return move(#edits > 0) end
    if anyway then
      notify.error(problem .. changed_list(changed))
      return move(false)
    end
    ask(
      problem,
      changed,
      "Rename the file although its references may stay as they are?",
      FILE_ONLY,
      function()
        move(false)
      end
    )
  end

  lsp_will_rename(old_path, new_path, function(edits, problems)
    if taken() then return end
    if #problems == 0 then return apply_and_move(edits, false) end
    -- before the edits of the other servers: after a "Cancel" nothing at all is changed
    ask(
      table.concat(problems, "\n"),
      {},
      "Rename anyway? References to it may keep the old name.",
      ANYWAY,
      function()
        apply_and_move(edits, true)
      end
    )
  end)
end

-- ── Public API ────────────────────────────────────────────────────────────────

---Byte column (0-based) just before the extension of `name`, or nil when the
---cursor should stay at the end (directory, no extension, dotfile like ".gitignore").
---@param name string
---@param is_dir boolean?
---@return integer?
function M.stem_end(name, is_dir)
  if is_dir then return nil end
  local dot = name:match("^.*()%.")
  if not dot or dot == 1 or dot == #name then return nil end
  return dot - 1
end

---Ask for a new name for the node under the cursor and rename it.
---
---`on_done` is called once when a name was given: with nil when the file is renamed, else with the reason.
---Without a UI nothing can be asked: a rename whose references a server could not update does not happen.
---@param on_done? fun(err: string?)
function M.rename_current(on_done)
  local done = on_done or function() end
  if not _adapter then return end
  local node = _adapter.get_current_node()
  if not node or not node.path then
    notify.warn("No node under cursor")
    return
  end

  local old_path = node.path
  local old_name = vim.fn.fnamemodify(old_path, ":t")
  local dir = path.parent(old_path)

  -- Start the reference scan NOW, while old_path still exists on disk, so it
  -- overlaps with the (potentially long) time the user spends typing a new
  -- name. The rename only happens inside `await`, i.e. strictly after this
  -- scan finished, so old_path is always still present while it runs — see
  -- refs.prefetch. (Returns an immediately-resolving handle when references
  -- are switched off, so the flow below stays the same either way.)
  local refs_handle = require("filetree.refs.settled").prefetch({ old_path }, { op = "rename" })

  local surf = require("ui.kit").input({
    title = "Rename to: ",
    default = old_name,
    on_submit = function(new_name)
      if not new_name or new_name == "" or new_name == old_name then return end
      new_name = path.slashify(new_name) -- accept "/" or "\" if renaming into a subdir
      local new_path = dir .. "/" .. new_name

      ---@param overwrite boolean
      ---@param asked table?  see `do_rename`
      local function proceed(overwrite, asked)
        refs_handle.await(function(result)
          do_rename(old_path, new_path, result, overwrite, done, asked)
        end, done)
      end

      -- a dangling link holds its name as well
      local exists = conflict.exists(new_path)
      if exists and case_clash.is_alias(old_path, new_path) then
        -- Only the case changed: `new_path` and `old_path` are the same entry
        -- on this filesystem. Not a real collision — mutate.move() (uv.fs_rename)
        -- re-cases it in place.
        proceed(false)
      elseif exists then
        local asked = conflict.identity(new_path)
        confirm_choice("'" .. new_name .. "' exists.", { "Overwrite", "Cancel" }, function(choice)
          if choice == "Overwrite" then return proceed(true, asked) end
          done("Rename cancelled: the target exists: " .. path.relative(new_path))
        end)
      else
        proceed(false)
      end
    end,
  })

  -- kit.input parks the cursor at the end of the line; for a file put it right
  -- before the extension so typing replaces just the stem.
  local stem_end = _cfg.cursor ~= "end" and M.stem_end(old_name, node.type == "directory") or nil
  if surf and stem_end then
    vim.schedule(function()
      if surf:is_valid() then pcall(vim.api.nvim_win_set_cursor, surf.winid, { 1, stem_end }) end
    end)
  end
end

-- ── Setup ─────────────────────────────────────────────────────────────────────

---@param config FiletreeSmartRenameConfig
---@param adapter FiletreeAdapter
function M.setup(config, adapter)
  if not config.enabled then return end
  _cfg = vim.tbl_deep_extend("force", vim.deepcopy(DEFAULTS), config)
  _adapter = adapter

  bind.bind("smart_rename", _cfg, {
    { name = "rename", field = "keymap", rhs = M.rename_current, desc = "LSP-aware rename" },
  })
end

function M.teardown()
  _adapter = nil
end

return M
