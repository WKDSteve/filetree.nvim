---@module 'filetree.features.org.session'
---@brief Save and restore tree scroll position and adapter root across sessions.
---@description
--- Persists per-project tree state to JSON:
---   - adapter name
---   - tree root directory
---   - scroll position (topline)
---   - cursor line
---   - a list of expanded directory paths (adapter-dependent; best-effort)
---
--- State is keyed by project root (detected via project_root feature or cwd).
--- On VimLeavePre the current state is written; on VimEnter (deferred) it is
--- restored.
---
--- User commands:
---   :FiletreeSessionSave
---   :FiletreeSessionRestore
---   :FiletreeSessionClear

local notify = require("filetree.util.notify").create("[filetree.session]")

local au = require("filetree.util.autocmd")
local tree_attach = require("filetree.util.tree_attach")
local bufutil = require("filetree.util.buffer")
local dir_reader = require("filetree.util.dir_reader")
local is_subpath = require("lib.nvim.fs.is_subpath")
local normkey = require("lib.nvim.fs.normkey")
local M = {}

--- Counts the restores asked for and the ones called off: a restore waits 100 ms for the tree, and
--- runs only when nothing newer came in between.
local _restore_gen = 0
--- The restore under way: its project, and until when (`vim.uv.hrtime`) it counts as such. An adapter
--- does not call back when another navigation took the place of the restore, hence the limit.
---@type { key: string, till: integer }?
local _restoring = nil
local RESTORE_LIMIT_NS = 5e9

--- How long the save on leaving Neovim waits for the folders it has to look at, all of them together.
--- One that has not answered by then (a network drive that is gone) is not touched: looking at it would
--- keep Neovim open for as long as it is silent.
M.LEAVE_LIMIT_MS = 500

--- The restore on the first attach of the tree has run, or was called off.
local _auto_restored = false

---@type FiletreeSessionConfig
local DEFAULTS = {
  enabled = false,
  auto_save = true,
  auto_restore = true,
  max_sessions = 50,
}

---@type FiletreeSessionConfig
local _cfg = vim.deepcopy(DEFAULTS)

---Option schema (see `filetree.config.schema`): exactly what
---`features.session` accepts. Keep it in step with the keys this module reads;
---`TESTS/config_schema.lua` fails when it drifts.
---@type FiletreeSchema
M.SCHEMA = {
  auto_save = "boolean",
  auto_restore = "boolean",
  max_sessions = { "number", min = 1 },
}

---@type FiletreeAdapter?
local _adapter = nil

---@type string  path to session JSON file
local _store_path = ""

-- Cap on `entry.expanded`'s length when restoring (SEC-33: a persisted
-- snapshot is untrusted, and a count needs a defined bound same as a type
-- does). Matches config/DEFAULTS.lua's `max_visible_nodes` default -- a
-- session cannot plausibly have more expanded directories than the tree
-- walk itself is willing to collect nodes for.
local MAX_EXPANDED_DIRS = 5000

-- ── Storage ───────────────────────────────────────────────────────────────────

---@class FiletreeSessionEntry
---@field adapter   string
---@field root      string?   Tree root dir at save time.
---@field topline   integer   Scroll position.
---@field cursor    integer   Cursor line number.
---@field expanded  string[]  Expanded directory paths (best-effort).
---@field saved_at  integer   Unix timestamp.

---@type table<string, FiletreeSessionEntry>  project_key → entry
local _sessions = {}

local function ensure_dir()
  require("lib.nvim.fs.mkdirp")(vim.fn.fnamemodify(_store_path, ":h"))
end

--- A store maps a project to its entry: a non-empty list is some other file.
---@param data any
---@return boolean
local function is_map(data)
  return type(data) == "table" and (next(data) == nil or not vim.islist(data))
end

---@param raw string
---@return boolean
local function is_store(raw)
  -- `load_store` reads through `readfile`, which drops a BOM
  local ok, data = pcall(vim.fn.json_decode, (raw:gsub("^\239\187\191", "")))
  return ok and is_map(data)
end

---"File missing" (nothing saved yet — fine) and "file present but broken"
---(unreadable, undecodable, or decoded to something other than a map) are
---NOT the same situation: `save_store()` unconditionally serializes the
---WHOLE `_sessions` table back over `_store_path`, so collapsing "broken" to
---the same silent empty `_sessions` as "missing" means the very next save —
---triggered by any project, not just the one whose entry was being read —
---permanently discards every other project's saved adapter, root, scroll
---position and expanded-dir list with no trace it ever existed. A broken
---file is therefore backed up before being treated as empty, and reported,
---instead of failing quietly.
local function load_store()
  if vim.fn.filereadable(_store_path) == 0 then return end -- first run: nothing to load, not an error

  local ok, content = pcall(vim.fn.readfile, _store_path)
  if ok and content and #content > 0 then
    local json_ok, data = pcall(vim.fn.json_decode, table.concat(content, "\n"))
    if json_ok and is_map(data) then
      _sessions = data
      return
    end
  end

  local _, backup, kerr = require("filetree.util.may_replace")(_store_path, is_store)
  if backup then
    notify.warn("Session store is corrupt; starting fresh (original kept at " .. backup .. ")")
  elseif kerr then
    notify.warn("Session store is unreadable or corrupt and is not overwritten: " .. kerr)
  end
end

---@param key string?  the project that changed; nil: the store as a whole (`clear_all`)
---@return boolean ok  false when the file must not be replaced
local function save_store(key)
  ensure_dir()
  -- Another Neovim may have saved its projects since this one read the file: take them over, or the
  -- last editor to be closed brings back the state of the time it was started for all of them.
  if key then
    local ok_read, content = pcall(vim.fn.readfile, _store_path)
    if not ok_read then
      local stat, _, code = (vim.uv or vim.loop).fs_stat(_store_path)
      if stat or code ~= "ENOENT" then
        -- writing now would drop every project this session has not read
        notify.warn("Session store not saved, it cannot be read: " .. tostring(content))
        return false
      end
    end
    local ok_json, disk = pcall(vim.json.decode, ok_read and table.concat(content, "\n") or "")
    if ok_json and is_map(disk) then
      disk[key] = _sessions[key]
      _sessions = disk
    end
  end
  -- Prune oldest if over limit
  local keys = vim.tbl_keys(_sessions)
  if #keys > _cfg.max_sessions then
    -- persisted data is untrusted: what is no entry, or has no time, goes first
    ---@param key_ string
    ---@return number
    local function saved_at(key_)
      local entry = _sessions[key_]
      return type(entry) == "table" and tonumber(entry.saved_at) or 0
    end
    table.sort(keys, function(a, b)
      return saved_at(a) < saved_at(b)
    end)
    for i = 1, #keys - _cfg.max_sessions do
      _sessions[keys[i]] = nil
    end
  end
  local ok, encoded = pcall(vim.fn.json_encode, _sessions)
  if not ok then return false end
  -- a store that does not decode (or cannot be read) is only replaced once its bytes are kept
  local safe, _, kerr = require("filetree.util.may_replace")(_store_path, is_store)
  if not safe then
    notify.warn("Session store not saved, it stays as it is: " .. tostring(kerr))
    return false
  end
  -- Temp file and rename (lib.nvim): a crash or a full disk mid-write keeps the previous store
  -- instead of truncating every project's saved state.
  local called, written, werr =
    pcall(require("lib.nvim.fs.write.atomic"), _store_path, encoded .. "\n")
  if not (called and written) then
    notify.warn("Session store not saved: " .. tostring(called and werr or written))
    return false
  end
  return true
end

-- ── Project key ───────────────────────────────────────────────────────────────

---The key of the project last known for certain.
---@type string?
local _known_key = nil

---The path a restore was asked for that has not taken place, because the project was not known. What
---is stored for that project is not in the tree, so a save must not take the tree for it.
---@type string?
local _unrestored = nil

---@return string
local function current_path()
  local name = vim.api.nvim_buf_get_name(0)
  return name ~= "" and name or vim.fn.getcwd()
end

---@param path string
---@return string key
---@return boolean complete  False when a slow folder has not answered yet: another project's state
---                          may lie under this key.
local function project_key(path)
  local ok_pr, pr = require("filetree.features").load("project_root")
  local raw
  local complete = true
  if ok_pr and pr and type(pr.find) == "function" then
    local sure
    raw, sure = pr.find(path)
    complete = sure ~= false
  else
    raw = vim.fn.getcwd()
  end
  -- Canonicalized (forward slashes, uppercase drive letter, realpath-
  -- resolved): `pr.find()` and `getcwd()` hand back whichever separator/case
  -- style their input happened to use, so the same project was silently
  -- keying two or more divergent entries in the store -- confirmed live via
  -- "E:/repos/lib.nvim" and "E:\repos\lib.nvim" sitting side by side in
  -- sessions.json for the one directory.
  local canon = normkey(raw)
  local key = canon ~= "" and canon or raw
  if complete then _known_key = key end
  return key, complete
end

---Run `cb` with the key of the project `path` lies in, once it is certain; with nil when the folder
---does not answer.
---@param path string
---@param cb fun(key: string?)
local function with_key(path, cb)
  local function run(known)
    if known == false then return cb(nil) end
    cb((project_key(path)))
  end
  local ok_pr, pr = require("filetree.features").load("project_root")
  if ok_pr and pr and type(pr.settle) == "function" then return pr.settle({ path }, run) end
  run()
end

-- ── Save / Restore ────────────────────────────────────────────────────────────

---What a save writes, taken from the tree at the moment it is asked for.
---@class FiletreeSessionSnapshot
---@field unrestored? string    `_unrestored` at that moment.
---@field view? { topline: integer, cursor: integer }  nil: there is no tree window.
---@field expanded? string[]    nil: nothing is known of the open folders.
---@field root? string

---@param key string
---@param snap FiletreeSessionSnapshot
---@param answered? table<string, boolean>  Paths asked before; one that is false here is not looked at.
local function store(key, snap, answered)
  ---@param path string
  ---@return string
  local function canon(path)
    return normkey(path, { realpath = not answered or answered[path] ~= false })
  end
  -- The tree shows a part of what is being restored: the store has all of it.
  if _restoring and _restoring.key == key and vim.uv.hrtime() < _restoring.till then return end
  ---@cast _adapter -? every caller has looked
  local before = _sessions[key] ---@type FiletreeSessionEntry?
  if type(before) ~= "table" or before.adapter ~= _adapter.name then before = nil end
  if
    before
    and snap.unrestored
    and is_subpath(canon(snap.unrestored), key, { realpath = false })
  then
    return
  end
  if before and not snap.view and not snap.expanded then return end

  local topline = snap.view and snap.view.topline or before and before.topline or 1
  local cursor = snap.view and snap.view.cursor or before and before.cursor or 1
  local expanded = snap.expanded or (before and before.expanded) or {}
  local root = snap.root

  -- The adapter's visual root can be caught mid-flight: cwd_sync's chdir
  -- fires DirChanged, and neo-tree's own bind_to_cwd re-roots the tree in
  -- response to it -- but debounced. BufHidden on the tree buffer (the other
  -- trigger for this save) fires synchronously and can read the OLD root
  -- before that debounce settles, persisting a stale ancestor (e.g.
  -- "E:/repos") under the new project's key ("E:/repos/ui.nvim"). Restoring
  -- that later jumps the cwd straight back out to it -- the exact bug this
  -- guards against. A root that is not the project itself or a directory
  -- inside it is never a legitimate per-project root, stale read or hand-
  -- edited store alike, so it is dropped rather than trusted.
  if root and root ~= "" then
    local nroot = canon(root)
    if nroot == "" or not is_subpath(nroot, key, { realpath = false }) then root = nil end
  end

  _sessions[key] = {
    adapter = _adapter.name,
    root = root,
    topline = topline,
    cursor = cursor,
    expanded = expanded,
    saved_at = os.time(),
  }
  save_store(key)
end

---Save the tree of the current project. Without a tree window only what is known is written: an
---editor that is opened for one file and closed again must not replace the saved state of the tree it
---never showed. In a slow folder the project may not be known yet: the state is written once it is.
---While Neovim ends, a folder that does not answer is not waited for: the state goes to the project
---known before if that one holds the file, else a message says that it was not saved.
function M.save()
  if not _adapter then return end

  local winid = _adapter.get_winid and _adapter.get_winid() or -1
  local shown = winid > 0 and vim.api.nvim_win_is_valid(winid)
  ---@type FiletreeSessionSnapshot
  local snap = {
    unrestored = _unrestored,
    view = shown
        and { topline = vim.fn.line("w0", winid), cursor = vim.api.nvim_win_get_cursor(winid)[1] }
      or nil,
    -- Optional API: a list, also an empty one, says what is open; nil says that nothing is known.
    expanded = _adapter.get_expanded_paths and _adapter.get_expanded_paths() or nil,
    -- `get_root_path`, not `get_root`: no adapter has ever had the shorter
    -- name, so this recorded `root = nil` for every session it saved.
    root = _adapter.get_root_path and _adapter.get_root_path() or nil,
  }

  local path = current_path()
  local answered = nil
  if vim.v.exiting ~= vim.NIL then
    local store_dir = vim.fs.dirname(_store_path)
    local ask = { store_dir, path }
    ask[#ask + 1] = snap.root
    ask[#ask + 1] = snap.unrestored
    answered = dir_reader.answers(ask, M.LEAVE_LIMIT_MS)
    if not answered[store_dir] then
      return notify.warn("Session not saved: " .. store_dir .. " does not answer")
    end
    if not answered[path] then
      local lexical = normkey(path, { realpath = false })
      if _known_key and is_subpath(lexical, _known_key, { realpath = false }) then
        return store(_known_key, snap, answered)
      end
      return notify.warn("Session not saved: " .. path .. " does not answer")
    end
  end
  local key, complete = project_key(path)
  if complete then return store(key, snap, answered) end
  -- Never under a guess. The project known before may hold the file as well; Neovim may be about to
  -- end, so that one is taken at once.
  if _known_key and is_subpath(normkey(path), _known_key, { realpath = false }) then
    return store(_known_key, snap, answered)
  end
  -- Neovim ends: nothing that comes later is written, and asking on would only hold it up.
  if vim.v.exiting ~= vim.NIL then return end
  with_key(path, function(late)
    if not _adapter then return end
    if not late then return notify.warn("Session not saved: the folder does not answer") end
    store(late, snap)
  end)
end

---Put the cursor and the view of the tree window back where `entry` has them.
---@internal
---@param entry table  One project of the store.
local function restore_view(entry)
  ---@cast _adapter -? both callers have looked
  _restoring = nil
  local winid = _adapter.get_winid and _adapter.get_winid() or -1
  if winid <= 0 or not vim.api.nvim_win_is_valid(winid) then return end

  -- Persisted data is untrusted: anything but a positive whole number is line 1.
  ---@param v any
  ---@return integer
  local function line_of(v)
    return type(v) == "number" and v >= 1 and v < math.huge and math.floor(v) or 1
  end
  local last = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(winid))
  -- Both in one call. `:normal! <n>zt` for the view would put the cursor on that line as well.
  pcall(vim.api.nvim_win_call, winid, function()
    vim.fn.winrestview({
      topline = math.min(line_of(entry.topline), last),
      lnum = math.min(line_of(entry.cursor), last),
      col = 0,
    })
  end)
end

---@param key string
---@param gen integer  The restore this belongs to, see `_restore_gen`.
local function restore_key(key, gen)
  local entry = _sessions[key]
  if type(entry) ~= "table" then return end

  ---@cast _adapter -? `M.restore` has looked
  -- Only restore if adapter matches
  if entry.adapter and entry.adapter ~= _adapter.name then return end

  _restoring = { key = key, till = vim.uv.hrtime() + RESTORE_LIMIT_NS }
  vim.defer_fn(function()
    -- called off (`skip_restore`) or overtaken by a later restore while it waited
    if gen ~= _restore_gen or not _adapter then return end
    -- Restore tree root -- same invariant as M.save(): a root outside the
    -- project it was saved under is stale or foreign data, not something to
    -- act on. Guards entries written before this check existed, and any
    -- future write path that skips M.save() (a hand-edited store, a script).
    if type(entry.root) == "string" and entry.root ~= "" and _adapter.set_root then
      local nroot = normkey(entry.root)
      if nroot ~= "" and is_subpath(nroot, key, { realpath = false }) then
        pcall(_adapter.set_root, entry.root)
      end
    end

    -- Restore expanded dirs. A persisted snapshot is untrusted (SEC-33):
    -- `entry.expanded` is re-validated as a list of strings, capped, before
    -- reaching the adapter -- `#entry.expanded` on a hand-edited store's
    -- non-table value would otherwise throw here, uncaught (this whole
    -- callback runs outside any pcall until the cursor/topline block below).
    if type(entry.expanded) == "table" and _adapter.expand_paths then
      local expanded = {}
      for _, p in ipairs(entry.expanded) do
        if type(p) == "string" then expanded[#expanded + 1] = p end
        if #expanded >= MAX_EXPANDED_DIRS then break end
      end
      if #expanded > 0 then
        -- An adapter that opens them in the background says so and calls back: the lines the saved
        -- cursor and view count from are only there after that.
        local ok, _, waits = pcall(_adapter.expand_paths, expanded, function()
          if gen == _restore_gen and _adapter then restore_view(entry) end
        end)
        if ok and waits then return end
      end
    end

    restore_view(entry)
  end, 100)
end

---Restore the tree of the current project. Which project that is may take a while to find out in a
---slow folder: the restore then follows once it is known.
function M.restore()
  if not _adapter then return end
  _restore_gen = _restore_gen + 1
  local gen = _restore_gen
  local path = current_path()
  _unrestored = path
  with_key(path, function(key)
    if gen ~= _restore_gen or not _adapter then return end
    if not key then
      notify.warn(
        "The tree was not restored: the folder does not answer. :Filetree session restore tries again"
      )
      return
    end
    -- The answer may be late: somebody who works on another project by now keeps the tree as it is.
    local now = current_path()
    if
      now ~= path
      and vim.bo.buftype == ""
      and not is_subpath(normkey(now), key, { realpath = false })
    then
      return
    end
    _unrestored = nil
    restore_key(key, gen)
  end)
end

---Somebody else restores the tree (a named session of sessions.nvim): call off a restore of this
---feature that is still waiting, and do not run the one on the first attach of the tree. Root and open
---folders from the per-project store would otherwise land on top of what the other side just set.
---`:FiletreeSessionRestore` and `restore()` keep working: this only stops what nobody asked for.
function M.skip_restore()
  _restore_gen = _restore_gen + 1
  _restoring = nil
  _unrestored = nil
  _auto_restored = true
end

function M.clear()
  with_key(current_path(), function(key)
    if not key then return notify.warn("Session not cleared: the folder does not answer") end
    _sessions[key] = nil
    if save_store(key) then notify.info("Session cleared for: " .. key) end
  end)
end

function M.clear_all()
  _sessions = {}
  if save_store() then notify.info("All sessions cleared") end
end

-- ── Setup ─────────────────────────────────────────────────────────────────────

---@type integer?
local _augroup = nil

---@param config FiletreeSessionConfig
---@param adapter FiletreeAdapter
function M.setup(config, adapter)
  if not config.enabled then return end
  _cfg = vim.tbl_deep_extend("force", vim.deepcopy(DEFAULTS), config)
  _adapter = adapter
  _store_path = vim.fn.stdpath("data") .. "/filetree/sessions.json"

  if _cfg.autocmds_enabled == false then
    _cfg.auto_save, _cfg.auto_restore = false, false
  end

  load_store()

  if _augroup then au.del_group(_augroup) end
  _augroup = au.group("filetree_session", true)

  if _cfg.auto_save then
    au.acmd("VimLeavePre", {
      group = _augroup,
      desc = "[filetree] Save the tree session before leaving Neovim",
      callback = M.save,
    })
    -- Also save when the tree buffer is hidden
    au.acmd("BufHidden", {
      group = _augroup,
      pattern = "*",
      desc = "[filetree] Save the tree session when the tree buffer is hidden",
      callback = function(ev)
        if bufutil.is_tree_buffer(ev.buf) then M.save() end
      end,
    })
  end

  if _cfg.auto_save and not _cfg.auto_restore then
    -- Leaving Neovim cannot wait for a slow folder: find out early which project this is.
    tree_attach.on_attach(function()
      with_key(current_path(), function() end)
    end)
  end

  if _cfg.auto_restore then
    -- Restore after the tree is opened, once per setup.
    _auto_restored = false
    tree_attach.on_attach(function()
      if _auto_restored then return end
      _auto_restored = true
      M.restore()
    end)
  end
end

function M.teardown()
  if _cfg.auto_save then pcall(M.save) end
  _adapter = nil
  if _augroup then
    au.del_group(_augroup)
    _augroup = nil
  end
end

return M
