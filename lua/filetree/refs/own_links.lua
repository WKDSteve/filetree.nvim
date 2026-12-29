---@module 'filetree.refs.own_links'
--- Outgoing links found INSIDE a moved/renamed/copied file's own content,
--- rewritten so they still resolve correctly now that the file's own
--- location changed — the mirror of the rest of this engine's INCOMING-refs
--- pipeline (`refs.resolve`/`refs.handle_result`): those ask "who points at
--- the file that moved, and how must THAT pointer read afterwards"; this
--- asks "what does the file that moved point at, and does that link text —
--- written for its OLD position — still mean the same thing from its NEW
--- one".
---
--- Pure gather step, the same split `refs.resolve()`/`refs.handle_result()`
--- already use: `M.collect` only returns `FiletreeRef`-shaped edit records
--- (each already resolved — there is no separate "who matches" step the way
--- incoming refs need one, since the file's own new position IS the move
--- that just happened). Confirmation, `apply.run` and undo are
--- `refs.handle_result`'s job, which folds this list in alongside the
--- incoming-refs one.

local outgoing = require("filetree.refs.outgoing")
local pathutil = require("filetree.refs.pathutil")
local registry = require("filetree.refs.registry")
local scan = require("filetree.refs.scan")
local settled = require("filetree.refs.settled")
local ftfs = require("filetree.util.fs")
local symlink = require("filetree.util.symlink")
local progress = require("filetree.util.progress")
local notify = require("filetree.util.notify").create("[filetree.refs]")

local M = {}

-- Per-tick cap on how many files' outgoing links get scanned+retargeted
-- before yielding, mirroring `refs/scan.lua`'s `WALK_CHUNK_SIZE` — a
-- directory move dropped straight into a project-wide "wiki" of a few
-- hundred markdown notes (this plugin's own typical use case) must not stall
-- the editor for the whole batch.
local CHUNK_SIZE = 20

---@internal
---Directories a directory-move walk never has reason to descend into, same
---list `refs/scan.lua` prunes for the incoming-refs side of this same
---concern.
---@param name string
---@return boolean
local function prune(name)
  return scan.PRUNE_DIRS[name] == true
end

---@internal
---Split `moves` into files moved directly and directories moved — a
---directory entry expands to per-file work in `expand_files` below, but is
---ALSO kept here (not just expanded) so a link that resolves under it can be
---remapped without re-deriving the same prefix walk twice.
---@param moves table<string, string>
---@return table<string, string> flat  old path key -> new path, non-directory moves only
---@return { old: string, new: string }[] dirs
local function moves_index(moves)
  local flat, dirs = {}, {}
  for old, new in pairs(moves) do
    if vim.fn.isdirectory(new) == 1 then
      dirs[#dirs + 1] = { old = old, new = new }
    else
      flat[pathutil.key(old)] = new
    end
  end
  return flat, dirs
end

---@internal
---A link's resolved (pre-move) target may itself be part of the SAME move
---batch — e.g. a folder moved together with an asset it links to. Remap it
---to its own new location too, rather than only re-anchoring the link from
---the referrer's new position.
---@param link { resolved: string, import?: FiletreeRefOwnImport }
---@param flat table<string, string>
---@param dirs { old: string, new: string }[]
---@return string path, boolean moved
local function remap_if_also_moved(link, flat, dirs)
  local resolved_old = link.resolved
  -- an import without an extension: the first file it may stand for
  for _, path in ipairs(next(flat) and link.import and link.import.candidates or { resolved_old }) do
    local hit = flat[pathutil.key(path)]
    if hit then return hit, true end
  end
  for _, d in ipairs(dirs) do
    if
      pathutil.under(resolved_old, d.old)
      and not (link.import and link.import.beside and pathutil.same(resolved_old, d.old))
    then
      return pathutil.remap_under(resolved_old, d.old, d.new), true
    end
  end
  return resolved_old, false
end

---@internal
---Expand `moves` (files and directories alike) into one `{old, new}` pair
---per FILE: a directory move needs its own outgoing links checked file by
---file, each against the correspondingly nested old path.
---
---Two safety filters apply, neither of which the caller can opt out of:
---
---  * `prune` skips `.git`/`node_modules`/`dist`/… subtrees entirely (not
---    just from the listing — from the walk itself, via `collect_recursive`'s
---    `ignore_fn`), the same set `refs/scan.lua` already prunes for the
---    incoming-refs side of this feature. Without it, moving a directory that
---    happens to contain a populated `node_modules` would enumerate and then
---    line-scan every file in it.
---  * A **symlink entry — the directory-walk case here, or a single moved
---    file that is itself a symlink, in the `else` branch below — is dropped
---    entirely, never scanned or rewritten.** `outgoing.scan` reads through a
---    symlink to its real target's content (`vim.fn.readfile` follows links),
---    and `refs.apply`'s `writefile` would write back through the same link —
---    i.e. straight into whatever file the symlink actually points at, which
---    can be *outside the project entirely* (a shipped repo/archive
---    containing a symlink masquerading as a note is enough to reach this).
---    Left un-rewritten instead, the same documented-scope-cut posture
---    `providers/markdown.lua`'s `retarget_link` already applies to
---    wikilinks: silently doing nothing is safe, guessing is not.
---@param moves table<string, string>
---@return { old: string, new: string }[]
local function expand_files(moves)
  local out = {}
  for old, new in pairs(moves) do
    if vim.fn.isdirectory(new) == 1 then
      for _, new_file in ipairs(ftfs.collect_recursive(new, "files", prune)) do
        if not symlink.is_link(new_file) then
          local rest = pathutil.relative(new_file, new)
          local old_file = (rest == ".") and old or pathutil.abs(old:gsub("/+$", "") .. "/" .. rest)
          out[#out + 1] = { old = old_file, new = new_file }
        end
      end
    elseif not symlink.is_link(new) then
      out[#out + 1] = { old = old, new = new }
    end
  end
  return out
end

---@internal
---Scan+retarget one `{old, new}` pair's outgoing links into `out`, resolving
---the project root fresh for THIS file unless the caller forced one — a
---batch that spans more than one nested project root (each with its own
---marker file) must not have a file from one root's links resolved against
---another's, the same per-path discipline `refs/init.lua`'s own `make_ctx`
---already applies on the incoming-refs side.
---
---The whole body runs under one `pcall`: unlike the fast (`total <=
---CHUNK_SIZE`) path, where an uncaught error here would still surface to
---`M.collect`'s own caller via the synchronous call stack, a chunked batch
---runs later chunks from inside their own `vim.schedule` tick -- an error
---there would abort `step()` with nothing left to call `cb`, silently
---hanging the whole batch's confirmation dialog and, through it, the
---caller's own completion signal (a move/rename feature's tree refresh).
---One bad file's root resolution or a bad link's retarget must cost that
---file's edits, never the rest of the batch -- same discipline
---`filetree.refs.outgoing`'s own scan already applies per line.
---@param pr { old: string, new: string }
---@param opts { root?: string, env: FiletreeRefEnvRoots }
---@param flat table<string, string>
---@param dirs { old: string, new: string }[]
---@param retargetable table<string, FiletreeRefProvider>
---@param out FiletreeRef[]
local function process_one(pr, opts, flat, dirs, retargetable, out)
  local ok, err = pcall(function()
    local file_root = opts.root or outgoing.resolve_root(pr.new)
    outgoing.scan(pr.new, {
      root = file_root,
      base = pr.old,
      env = opts.env,
      imports = true,
    }, function(links)
      for _, link in ipairs(links) do
        local provider = retargetable[link.provider]
        if provider then
          local final_abs, target_moved = remap_if_also_moved(link, flat, dirs)
          local rok, new_target = pcall(provider.retarget_link, link, final_abs, {
            root = file_root,
            env = opts.env,
            target_moved = target_moved,
            moved_to = function(path)
              local new, moved = remap_if_also_moved({ resolved = path }, flat, dirs)
              return moved and new or nil
            end,
          })
          if
            rok
            and type(new_target) == "string"
            and new_target ~= ""
            and new_target ~= link.target
          then
            out[#out + 1] = {
              file = pr.new,
              line = link.line,
              col = link.col,
              text = link.text,
              target = link.target,
              new_target = new_target,
              provider = link.provider,
              source = link.resolved,
              display = link.display,
            }
          end
        end
      end
    end)
  end)
  if not ok then
    notify.debug(string.format("own_links: failed to process %s: %s", pr.new, tostring(err)))
  end
end

---Outgoing-link edit records for every file in `moves`, after its own move —
---each already resolved and retargeted. Providers without a `retarget_link`
---contribute nothing here, and neither does one whose language a server has
---just taken care of (`opts.lsp_handled`, see `refs.prefer_lsp`).
---
---Always asynchronous (even a small batch is handed to `cb` via one
---`vim.schedule`, matching `refs/scan.lua`'s own small-case convention) — a
---batch under `scan.max_files` runs in one uninterrupted pass; a larger one
---(directory move dropped on a big note vault) is chunked `CHUNK_SIZE` files
---per event-loop tick with a `[filetree.refs]` progress indicator, same
---shape as `refs/scan.lua`'s ripgrep-free fallback walk, so this never
---freezes the editor for the whole batch.
---@param moves table<string, string>  old path -> new path (already landed on disk)
---@param opts { op: "rename"|"move"|"copy", root?: string, cfg: FiletreeRefsConfig, lsp_handled?: boolean }
---@param cb fun(edits: FiletreeRef[])
function M.collect(moves, opts, cb)
  cb = cb or function() end
  local cfg = opts.cfg
  local ol = cfg.outgoing_links or {}
  ---@type FiletreeRefEnvRoots
  local env = {
    names = ol.env_vars or {},
    -- `$NVIM_CONFIG_DIR` (stdpath("config")) is always recognized, whatever
    -- the registry's own `nvim_config` says.
    nvim_config = true,
  }

  ---@type table<string, FiletreeRefProvider>
  local retargetable = {}
  for _, p in ipairs(registry.enabled(cfg)) do
    local by_server = opts.lsp_handled and cfg.prefer_lsp and not p.lsp_exempt
    if type(p.retarget_link) == "function" and not by_server then retargetable[p.name] = p end
  end
  -- Scheduled, not called inline: every other exit from this function calls
  -- `cb` from inside a `vim.schedule` (see below), and a caller (handle_result)
  -- pcall-wraps the INITIATING call to catch a synchronous setup failure --
  -- if `cb` ran inline here and itself raised, that pcall would report this
  -- call as failed and invoke its own fallback, double-firing `cb`.
  if not next(retargetable) then
    return vim.schedule(function()
      cb({})
    end)
  end

  local flat, dirs = moves_index(moves)
  local files = expand_files(moves)

  local max_files = (cfg.scan and cfg.scan.max_files) or 5000
  local capped = #files > max_files
  local total = capped and max_files or #files
  if capped then
    notify.warn(string.format("own outgoing-link scan stopped at %d file(s)", max_files))
  end

  local out = {}
  local file_opts = { root = opts.root, env = env }

  -- The files whose project root has to be known: none when the caller names one for all.
  local function new_paths(from, to)
    local paths = {}
    for i = from, opts.root and 0 or to do
      paths[#paths + 1] = files[i].new
    end
    return paths
  end

  -- The files are moved by now, so there is nothing to call off: their links stay as they are.
  local function not_known()
    notify.warn("A folder does not answer: the links in the moved file(s) were not checked")
    cb(out)
  end

  if total <= CHUNK_SIZE then
    return settled.run(new_paths(1, total), function(known)
      if not known then return vim.schedule(not_known) end
      for i = 1, total do
        process_one(files[i], file_opts, flat, dirs, retargetable, out)
      end
      vim.schedule(function()
        cb(out)
      end)
    end)
  end

  local h = progress.create({ title = "[filetree.refs]" })
  local i = 0

  local function step()
    if h and h.cancelled then
      -- Edits found so far are still reported -- a partial rewrite offer is
      -- more useful than none.
      return cb(out)
    end

    local last = math.min(i + CHUNK_SIZE, total)
    settled.run(new_paths(i + 1, last), function(known)
      if not known then
        if h then h:finish("stopped") end
        return not_known()
      end
      for j = i + 1, last do
        process_one(files[j], file_opts, flat, dirs, retargetable, out)
      end
      i = last

      if h then h:update({ text = "scanning own links…", current = i, total = total }) end

      if i < total then
        -- from a timer: what `vim.schedule` queues runs before the editor looks at the keyboard again
        vim.defer_fn(step, 0)
        return
      end

      if h then h:finish(string.format("%d own-link edit(s) found", #out)) end
      cb(out)
    end)
  end

  step()
end

return M
