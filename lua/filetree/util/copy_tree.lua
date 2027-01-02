---@module 'filetree.util.copy_tree'
---@brief Copy a file, a symlink or a whole directory tree in-process, on lib.nvim's
--- `cross.fs.mutate` primitives (libuv, no shell, no program started). Shared by `copy_move` (paste of
--- a copy) and `safety.backup` (backup before a destructive operation), so both copy one way.
---
---   local copy_tree = require("filetree.util.copy_tree")
---   local ok, err = copy_tree.copy(src, dst)   -- dst must not exist yet

local bit = require("bit")
-- Central FS-mutation chokepoint (libuv-based, no shell). Retries transient Windows sharing errors
-- (EPERM/EACCES/EBUSY) that a raw uv.fs_copyfile would surface as a hard failure.
local fsops = require("lib.nvim.cross.fs.mutate")
local symlink = require("filetree.util.symlink")
local case_clash = require("filetree.util.case_clash")

local M = {}

---Recreate the symlink at `src` as a new symlink at `dst`, pointing at the same (possibly relative)
---target, instead of letting a plain file/directory copy dereference it. Two reasons this matters,
---not just fidelity: a dereferenced *directory* symlink would deep-copy whatever it points at
---(potentially huge, and unboundedly recursive through a symlink cycle -- `dir` below has no cycle
---guard because a real directory tree cannot contain one), and a dereferenced *file* symlink
---silently turns a link into an independent full copy of its target's content.
---@param src string
---@param dst string
---@return boolean ok
---@return string? err  libuv-style failure reason, when not ok
function M.symlink(src, dst)
  local target = (vim.uv or vim.loop).fs_readlink(src)
  if not target then return false, "could not read the symlink's own target" end
  return fsops.symlink(target, dst, vim.fn.isdirectory(src) == 1)
end

---@internal
---Copy what is neither a link nor a folder. A named pipe or a device is refused: reading it waits for somebody to write
---to it, and Neovim with it.
---@param src string
---@param dst string
---@return boolean ok
---@return string? err
local function copy_file(src, dst)
  local stat = vim.uv.fs_stat(src)
  if stat and stat.type ~= "file" then
    return false, ("%s is no regular file (%s)"):format(src, stat.type)
  end
  local ok, err = fsops.copy_file(src, dst)
  return ok == true, err
end

---@internal
---`M.dir` without the top folder itself: `root` is the path of that one, which lies below the source
---when a folder is copied into itself. It must not be copied into itself again: each round would find
---the folder the last one made, until the path is too long. Not told by the inode number alone: a
---file id of NTFS has 64 bits and a Lua number 53, so another folder may show the same one, and it
---would silently be missing from the copy.
---@param src string
---@param dst string
---@param root string?
---@param tick fun()?  called before each entry
---@return boolean ok
---@return string? err
local function copy_dir(src, dst, root, tick)
  -- Asked before anything is made. Not readdir(): it answers an empty list for a folder that may not be listed, and
  -- the copy was an empty folder that counted as done.
  local scan, unread = vim.uv.fs_scandir(src)
  if not scan then return false, unread end
  local names = {}
  while true do
    local name = vim.uv.fs_scandir_next(scan)
    if not name then break end
    names[#names + 1] = name
  end
  table.sort(names)
  -- The rights of the source, as `cp` has them: a private folder does not become one everybody can list. Its owner
  -- may write until what belongs in it is there.
  local stat = vim.uv.fs_stat(src)
  local mode = stat and stat.mode % 512 or 493 -- 0777, 0755
  -- raises instead of reporting when it may not be made
  local made, why = pcall(vim.fn.mkdir, dst, "p", bit.bor(mode, 448)) -- 0700
  if not made then return false, tostring(why) end
  root = root or dst
  for _, name in ipairs(names) do
    if tick then tick() end
    local s = src .. "/" .. name
    local d = dst .. "/" .. name
    local ok, err
    if symlink.is_link(s) then
      ok, err = M.symlink(s, d)
    elseif vim.fn.isdirectory(s) == 1 then
      if case_clash.same_file(s, root) then
        ok = true
      else
        ok, err = copy_dir(s, d, root, tick)
      end
    else
      ok, err = copy_file(s, d)
    end
    if not ok then return false, err end
  end
  local copied = vim.uv.fs_stat(dst)
  if copied and bit.band(mode, 448) ~= 448 then
    vim.uv.fs_chmod(dst, bit.band(copied.mode, mode)) -- what the umask took away stays away
  end
  return true, nil
end

---Recursively copy the directory `src` to `dst` (shell-agnostic: works identically whether &shell
---is cmd.exe, PowerShell, or a POSIX shell). Symlinks inside are recreated, not followed. `dst` may
---lie inside `src`: the copy then holds everything but itself.
---@param src string
---@param dst string
---@param tick fun()?  Called before each entry; may yield (`filetree.util.slices`).
---@return boolean ok
---@return string? err  libuv-style failure reason of whichever entry failed first
function M.dir(src, dst, tick)
  return copy_dir(src, dst, nil, tick)
end

---Copy `src` (a file, a symlink or a directory) to `dst`. No collision handling: the caller has
---already decided what to do about an existing `dst`.
---@param src string
---@param dst string
---@param tick fun()?  Called before each entry of a folder; may yield (`filetree.util.slices`).
---@return boolean ok
---@return string? err  libuv-style failure reason, when not ok
function M.copy(src, dst, tick)
  if symlink.is_link(src) then return M.symlink(src, dst) end
  if vim.fn.isdirectory(src) == 1 then return M.dir(src, dst, tick) end
  return copy_file(src, dst)
end

return M
