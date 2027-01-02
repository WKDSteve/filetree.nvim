---@module 'filetree.util.buffer'
---@brief Buffer validation and window-context utilities.

local path = require("filetree.util.path")
local au = require("filetree.util.autocmd")

local M = {}

---Is `bufnr` one of the tree plugin's own buffers?
---
---Asks the active adapter for its filetypes instead of testing against a
---hardcoded pair. Eight features tested `ft == "neo-tree" or ft == "NvimTree"`
---inline -- ten copies of the same line -- which meant every one of them
---silently did nothing under netrw, oil or mini_files, all of which filetree
---otherwise supports. The adapters have declared their own `filetypes` the
---whole time.
---
---Falls back to the neo-tree/nvim-tree pair only when no adapter is resolved
---yet, which is what `tree_attach` already does for its FileType pattern.
---@param bufnr integer|nil  Defaults to the current buffer.
---@return boolean
function M.is_tree_buffer(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then return false end
  local ft = vim.bo[bufnr].filetype

  local ok, ft_mod = pcall(require, "filetree")
  local adapter = ok and type(ft_mod.adapter) == "function" and ft_mod.adapter() or nil
  local types = (adapter and type(adapter.filetypes) == "table" and #adapter.filetypes > 0)
      and adapter.filetypes
    or { "neo-tree", "NvimTree" }

  for _, t in ipairs(types) do
    if ft == t then return true end
  end
  return false
end

---Filetypes treated as tree/explorer windows — never valid editor targets.
---@type table<string, true>
M.TREE_FT = {
  ["neo-tree"] = true,
  ["NvimTree"] = true,
  ["netrw"] = true,
  ["oil"] = true,
  ["minifiles"] = true,
  ["filetree"] = true,
}

-- Buffer-validity cache. Deliberately a TTL + explicit-invalidation cache, NOT
-- `lib.nvim.memo` (which is pure LRU memoization): buffer validity changes over
-- time (a buffer can become unlisted, unreadable, or wiped without our seeing a
-- BufDelete), so results must expire (TTL) and be invalidatable — semantics memo
-- does not provide. Cleanup on deletion is the `BufDelete` autocmd below
-- (`M.invalidate`), not table GC: a plain integer bufnr is never a
-- collectible value, so `setmetatable(_cache, { __mode = "k" })` — tried
-- here previously — never actually dropped anything on its own.
---@type table<integer, {valid:boolean, timestamp:number}>
local _cache = {}

local CACHE_TTL = 1000 -- ms

---@type boolean
local _hooked = false

---Install the BufDelete autocmd that keeps the cache clean. Lazy (first cache
---write) so requiring this module has no side effect; nothing can be cached
---before that, so there is nothing to invalidate earlier.
local function ensure_hook()
  if _hooked then return end
  _hooked = true
  au.create("BufDelete", function(args)
    M.invalidate(args.buf)
  end, {
    -- Lowercase-prefixed like every other group here: `bindings.autocmds` picks
    -- this plugin's records out by a `^filetree` match on the group name, and
    -- `FiletreeBufferCache` fell straight through it.
    group = au.group("filetree_buffer_cache", true),
    desc = "[filetree] Drop a deleted buffer from the buffer cache",
  })
end

---Return true when bufnr is a valid, normal, listed file buffer with a readable path.
---@param bufnr integer|nil  0 or nil = current buffer.
---@return boolean
function M.is_valid_file_buffer(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()

  local cached = _cache[bufnr]
  local now = (vim.uv or vim.loop).now()
  if cached and (now - cached.timestamp < CACHE_TTL) then return cached.valid end

  local valid = true
  if not vim.api.nvim_buf_is_valid(bufnr) then
    valid = false
  elseif not vim.api.nvim_buf_is_loaded(bufnr) then
    valid = false
  elseif vim.bo[bufnr].buftype ~= "" then
    valid = false
  elseif not vim.bo[bufnr].buflisted then
    valid = false
  else
    local name = vim.api.nvim_buf_get_name(bufnr)
    if not name or name == "" then
      valid = false
    elseif vim.fn.filereadable(name) ~= 1 then
      valid = false
    end
  end

  ensure_hook()
  _cache[bufnr] = { valid = valid, timestamp = now }
  return valid
end

---Invalidate cache entry for a buffer (e.g. on BufDelete).
---@param bufnr integer
function M.invalidate(bufnr)
  _cache[bufnr] = nil
end

---Return {buf, file, dir} for bufnr, or nil if the buffer is not a valid file.
---@param bufnr integer|nil
---@return {buf:integer, file:string, dir:string}|nil
function M.context(bufnr)
  if not M.is_valid_file_buffer(bufnr) then return nil end
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local file = vim.api.nvim_buf_get_name(bufnr)
  return { buf = bufnr, file = file, dir = vim.fn.fnamemodify(file, ":p:h") }
end

---True for a buffer that is exactly the shape of a stray, freshly-spawned
---[No Name] buffer: normal buftype, unnamed, listed, unmodified, empty.
---Deliberately state-based rather than tag-based, so it only ever matches the
---shape Neovim itself creates as a fallback — a buffer a plugin creates on
---purpose for scratch/temp input almost always sets `buftype` (e.g. "nofile",
---"acwrite") or `nobuflisted`, so it never matches here.
---@param bufnr integer
---@return boolean
function M.is_stray_no_name(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then return false end
  if vim.bo[bufnr].buftype ~= "" then return false end
  if not vim.bo[bufnr].buflisted then return false end
  if vim.bo[bufnr].modified then return false end
  if vim.api.nvim_buf_get_name(bufnr) ~= "" then return false end
  if vim.api.nvim_buf_line_count(bufnr) > 1 then return false end
  return (vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1] or "") == ""
end

---Find a real (named, listed, loaded, normal-buftype) buffer to redirect a
---stray [No Name] window to. Prefers the alternate buffer (`#`) so the window
---lands on "the next file", matching `close_for_path`'s own replacement
---policy. Deliberately only ever returns a *named* buffer — swapping one
---blank buffer for another blank one would defeat the point.
---@param exclude table<integer, true>  Buffer numbers to skip (e.g. the one just deleted).
---@param root string?  Only a file below this folder.
---@return integer?
function M.find_named_buffer(exclude, root)
  local function usable(b)
    return b
      and b > 0
      and not exclude[b]
      and vim.api.nvim_buf_is_valid(b)
      and vim.api.nvim_buf_is_loaded(b)
      and vim.bo[b].buflisted
      and vim.bo[b].buftype == ""
      and vim.api.nvim_buf_get_name(b) ~= ""
      and (not root or path.is_under(vim.api.nvim_buf_get_name(b), root))
  end
  local alt = vim.fn.bufnr("#")
  if usable(alt) then return alt end
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if usable(b) then return b end
  end
  return nil
end

---What `find_by_path` answers, for many paths at once: the buffers and their names are read once and
---not once per path (an edit of a language server can name a thousand files with a buffer each). For
---one pass: a buffer made or renamed afterwards is not seen.
---@return fun(target: string): integer
function M.finder()
  local platform = require("filetree.util.platform")
  local function key(p)
    p = path.slashify(p)
    return platform.is_windows() and vim.fn.tolower(p) or p
  end
  local function parts(p)
    local dir, base = path.slashify(p):match("^(.*)/([^/]+)$")
    return dir, base
  end
  local resolved_dirs = {} ---@type table<string, string>
  local function resolved(dir)
    local out = resolved_dirs[dir]
    if not out then
      out = key(vim.uv.fs_realpath(dir ~= "" and dir or "/") or dir)
      resolved_dirs[dir] = out
    end
    return out
  end

  local by_key = {} ---@type table<string, integer>
  ---@type table<string, { buf: integer, name: string, dir: string, base: string }[]>
  local by_base = {}
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(bufnr)
    local k = key(name)
    by_key[k] = by_key[k] or bufnr
    local dir, base = parts(name)
    if dir then
      local folded = vim.fn.tolower(base)
      by_base[folded] = by_base[folded] or {}
      table.insert(by_base[folded], { buf = bufnr, name = name, dir = dir, base = base })
    end
  end

  return function(target)
    local exact = by_key[key(target)]
    if exact then return exact end
    -- The same file by another way: through a linked folder (`/var` is a link on macOS, and Neovim
    -- resolves it in a buffer's name) or, where the filesystem folds case, in another spelling. The
    -- folder is resolved and not the file, which may be deleted by now.
    local dir, base = parts(target)
    if not dir then return -1 end
    local others = by_base[vim.fn.tolower(base)]
    if not others then return -1 end
    local real_dir = resolved(dir)
    local case_clash = require("filetree.util.case_clash")
    for _, other in ipairs(others) do
      if key(other.base) == key(base) and resolved(other.dir) == real_dir then return other.buf end
      if case_clash.same_file(other.name, target) then return other.buf end
    end
    return -1
  end
end

---The buffer whose file is exactly `target`, or -1. Not `vim.fn.bufnr(path)`: that reads its argument
---as a pattern and also answers with the one buffer whose name merely contains it -- `notes.md.bak`
---for `notes.md`, any open file for the folder it lies in.
---@param target string  absolute path
---@return integer
function M.find_by_path(target)
  return M.finder()(target)
end

---Find the last window in the current tabpage that holds a valid file buffer.
---`exclude_win` is skipped (pass the tree's winid to exclude it).
---@param exclude_win integer|nil
---@return integer|nil bufnr, integer|nil winid
function M.find_last_normal_buffer(exclude_win)
  local wins = vim.api.nvim_tabpage_list_wins(0)
  for i = #wins, 1, -1 do
    local win = wins[i]
    if win ~= exclude_win and vim.api.nvim_win_is_valid(win) then
      local buf = vim.api.nvim_win_get_buf(win)
      if M.is_valid_file_buffer(buf) then return buf, win end
    end
  end
  return nil, nil
end

---Find the most-recently-focused normal editor window: non-tree filetype,
---editable (`buftype == ""`), non-floating. Prefers the alternate window
---(`winnr("#")`), then falls back to the first matching window.
---Replaces the per-feature `find_adjacent_win()` / `find_editor_win()` helpers.
---@param exclude_win integer|nil  Window to skip (e.g. the tree window).
---@return integer|nil winid
function M.find_editor_win(exclude_win)
  local function is_editor(win)
    if not win or win == 0 or win == exclude_win then return false end
    if not vim.api.nvim_win_is_valid(win) then return false end
    if vim.api.nvim_win_get_config(win).relative ~= "" then return false end -- float
    local buf = vim.api.nvim_win_get_buf(win)
    -- a file the own tree shows from HEAD is a special buffer in an ordinary editor window
    if vim.bo[buf].buftype ~= "" and not vim.b[buf].filetree_hidden then return false end
    return not M.TREE_FT[vim.bo[buf].filetype]
  end

  local prev = vim.fn.win_getid(vim.fn.winnr("#"))
  if is_editor(prev) then return prev end

  -- this tab only: a window of another one would open the file out of sight and take the cursor there
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if is_editor(win) then return win end
  end
  return nil
end

---What a buffer name is to the entry `target`: `""` when it names it, the part below it (without the slash) when
---`target` is a folder it lies in, nil otherwise. As spelled first, then with the folder resolved: Neovim resolves a
---linked folder in the name of a buffer, the tree does not. The entry itself is never resolved: a link that is renamed
---or deleted is not the file it leads to, and that file's buffers are none of its business.
---@param target string
---@param seen? table<string, string>  The folders resolved so far, see `path.entry_key`.
---@return fun(name: string): string?
local function relation_to(target, seen)
  seen = seen or {}
  local spelled, entry = path.slashify(target), nil
  local function rest(name, to)
    if name == to then return "" end
    return name:sub(1, #to + 1) == to .. "/" and name:sub(#to + 2) or nil
  end
  return function(name)
    name = path.slashify(name)
    local found = rest(name, spelled)
    if found then return found end
    entry = entry or path.entry_key(target, seen)
    local key, real = path.entry_key(name, seen)
    found = rest(key, entry)
    return found and real:sub(#real - #found + 1)
  end
end

---`lib.nvim.fs.moved_buffers`, or nil and why not: a plugin manager can update filetree.nvim and leave lib.nvim behind.
---Whoever renames asks first and leaves the file where it is without it: a buffer that is missed writes the old file
---again.
---@return table? moved_buffers
---@return string? reason
function M.moved_buffers()
  local found, mod = pcall(require, "lib.nvim.fs.moved_buffers")
  if found then return mod, nil end
  local missing = tostring(mod):match("module '(lib%.nvim[%w_.]*)'")
  if not missing then error(mod, 0) end
  return nil,
    ("needs %s, which the installed lib.nvim does not have: update lib.nvim"):format(missing)
end

---The open buffers of `old_path`, and of the files below it when it is a folder, each with its name once that is
---`new_path`. For `follow`; call it before the move, a link that leads below a moved folder is dead afterwards.
---@param old_path string
---@param new_path string
---@return Lib.Fs.MovedBuffer[]
function M.plan_relocate(old_path, new_path)
  local moved_buffers, reason = M.moved_buffers()
  if not moved_buffers then error(reason, 0) end
  -- slashify: a path from a tree adapter can have the other separators than the name of a buffer
  return moved_buffers.plan(path.slashify(old_path), path.slashify(new_path))
end

---Give the open buffers of a file or folder that was moved or renamed on disk (copy_move's cut+paste, move,
---rename_batch, smart_rename) their new names, so that none lingers under a path that no longer exists while a second,
---disconnected one is made for the file at its new place. How that goes is told in `lib.nvim.fs.moved_buffers`: unsaved
---changes stay, a buffer without any is read again. One that cannot get its name (E95, another buffer has it) is
---reported.
---@param plan Lib.Fs.MovedBuffer[]  What `plan_relocate` answered before the move.
---@return integer  count of buffers relocated
function M.follow(plan)
  local left, count = require("lib.nvim.fs.moved_buffers").follow(plan)
  for _, item in ipairs(left) do
    require("filetree.util.notify").create("[filetree.buffer]").warn(item.text)
  end
  return count
end

---Both in one, for a move that is over already.
---@param old_path string
---@param new_path string
---@return integer  count of buffers relocated
function M.relocate(old_path, new_path)
  return M.follow(M.plan_relocate(old_path, new_path))
end

---The buffers with unsaved changes that `close_for_path` would drop for these paths: for the question before a delete.
---@param paths string[]
---@return integer[]
function M.unsaved_for_paths(paths)
  local unsaved = vim.tbl_filter(function(bufnr)
    return vim.bo[bufnr].modified and vim.api.nvim_buf_get_name(bufnr) ~= ""
  end, vim.api.nvim_list_bufs())
  if #unsaved == 0 then return {} end
  local found, seen = {}, {}
  for _, target in ipairs(paths) do
    local below = relation_to(target, seen)
    for i = #unsaved, 1, -1 do
      if below(vim.api.nvim_buf_get_name(unsaved[i])) then
        found[#found + 1] = table.remove(unsaved, i)
      end
    end
  end
  return found
end

---Force-close every open buffer whose file is `path` (or, for a directory,
---nested anywhere under it) after that path has been sent to trash / deleted
---on disk, so no buffer lingers pointing at a file that no longer exists.
---
---Deliberately force-deletes (`force = true`), discarding any unsaved changes
---in a modified buffer: the backing file is already gone, so there is nothing
---left to save it back to, and leaving the buffer open just invites a confusing
---"E211: File no longer available" write later. (This matches the behavior of
---the neo-tree trash config this replaces.) Callers that want a softer policy
---should ask `unsaved_for_paths` before trashing and prompt/skip.
---
---Both `path` and every buffer name are normalized to forward slashes before
---comparison — a path sourced from a tree adapter's node.path can use a
---different separator convention than `nvim_buf_get_name()` returns on Windows,
---which would otherwise make every comparison silently miss (the same
---separator-mismatch class of bug fixed across the adapters and in relocate()).
---A linked folder on the way is seen through, the deleted entry itself is not:
---the buffer of a file a deleted link led to stays, see `relation_to`.
---
---Before deleting a buffer that is displayed in one or more windows, each of
---those windows is first switched to another real, listed file buffer (the
---alternate `#` when suitable, else any other loaded listed buffer). Otherwise
---Neovim, needing to keep the window open, would replace the deleted buffer
---with a fresh empty [No Name] buffer — which is not only pointless when other
---buffers exist, but also perturbs the window layout (e.g. a tree plugin
---repositioning around the new buffer). Only when NO other suitable buffer
---exists at all is the window left for Neovim's default [No Name] fallback.
---@param target_path string  Absolute path of the trashed/deleted file or directory.
---@param seen? table<string, string>  One table for a batch whose items are all deleted by now, so that the folder
---  of a buffer is resolved once and not once per item (see `path.entry_key`).
---@return integer  count of buffers closed
function M.close_for_path(target_path, seen)
  local below = relation_to(target_path, seen)

  -- Collect the buffers to close.
  local doomed, doomed_set = {}, {}
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      local name = vim.api.nvim_buf_get_name(bufnr)
      if name ~= "" then
        if below(name) then
          doomed[#doomed + 1] = bufnr
          doomed_set[bufnr] = true
        end
      end
    end
  end
  if #doomed == 0 then return 0 end

  ---A real, listed, loaded file buffer that is NOT itself being deleted — a safe
  ---thing to show in a window whose buffer is about to go. Prefers a *named*
  ---file (so the window lands on an actual next file, per "focus the next
  ---available buffer"), trying the alternate `#` first, then any other named
  ---buffer, and only as a last resort an unnamed-but-existing listed buffer —
  ---which is still better than making Neovim spawn a brand-new [No Name].
  ---@return integer?
  local function replacement()
    local function usable(b)
      return b
        and b > 0
        and not doomed_set[b]
        and vim.api.nvim_buf_is_valid(b)
        and vim.api.nvim_buf_is_loaded(b)
        and vim.bo[b].buflisted
        and vim.bo[b].buftype == ""
    end
    local function named(b)
      return usable(b) and vim.api.nvim_buf_get_name(b) ~= ""
    end
    local alt = vim.fn.bufnr("#")
    if named(alt) then return alt end
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if named(b) then return b end
    end
    -- No named file left — reuse any existing listed buffer rather than create one.
    if usable(alt) then return alt end
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if usable(b) then return b end
    end
    return nil
  end

  local count = 0
  for _, bufnr in ipairs(doomed) do
    -- Re-point every window showing this buffer to a replacement first, so the
    -- delete below doesn't spawn a [No Name] to fill the vacated window.
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == bufnr then
        local repl = replacement()
        if repl then pcall(vim.api.nvim_win_set_buf, win, repl) end
      end
    end
    if pcall(vim.api.nvim_buf_delete, bufnr, { force = true }) then count = count + 1 end
  end
  return count
end

return M
