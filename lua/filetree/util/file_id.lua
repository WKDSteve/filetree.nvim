---@module 'filetree.util.file_id'
--- Whether two stats are of one file. A file number above 2^53 (usual on NTFS) is rounded in Lua: files made one
--- after the other often read the same, and some 6 % of them with the same size and times too (an unpacked archive, a
--- checkout). Different numbers still prove two files; equal ones above 2^53 prove nothing.

local M = {}

local EXACT = 2 ^ 53

---Whether `ino` is a number Lua holds as it is. A number with its highest bit set (NTFS) can arrive negative.
---@param ino integer
---@return boolean
function M.exact(ino)
  return math.abs(ino) < EXACT
end

---@param a { sec: integer, nsec: integer }?
---@param b { sec: integer, nsec: integer }?
---@return boolean
local function same_time(a, b)
  if not a or not b then return a == b end
  return a.sec == b.sec and a.nsec == b.nsec
end

---Above 2^53 this only tells files apart, `true` is no proof; with two paths ask `M.same_file`.
---There the size and the modification time have to agree as well, and both, read at once, the creation and the
---change time. Not after a move: it changes the change time, and on NTFS a file moved to a name that was in use
---seconds before gets the creation time of that one.
---@param a table  A stat, or what was kept of one: `dev`, `ino`, `size`, `mtime`, `birthtime`, `ctime`.
---@param b table
---@param at_once boolean?  Both were read just now, and nothing moved in between.
---@return boolean  false also without a number (0, nil): nothing is proven then.
function M.same(a, b, at_once)
  if not a.ino or a.ino == 0 or a.dev ~= b.dev or a.ino ~= b.ino then return false end
  if M.exact(a.ino) then return true end
  return a.size == b.size
    and same_time(a.mtime, b.mtime)
    and (not at_once or (same_time(a.birthtime, b.birthtime) and same_time(a.ctime, b.ctime)))
end

---Where `path` really leads. A link keeps its own name: only its folder is resolved, never its target.
---@param path string
---@param stat table
---@return string?
local function resolved(path, stat)
  local uv = vim.uv or vim.loop
  if stat.type ~= "link" then return uv.fs_realpath(path) end
  local dir = uv.fs_realpath(vim.fs.dirname(path))
  return dir and (dir .. "/" .. vim.fs.basename(path))
end

---Whether two stats, both read just now, are one file; with the two paths also above 2^53. The call of
---`lib.nvim.fs.same_file` (to be taken from there later).
---
---true: one file. false: two. nil: cannot be told, and the caller takes its safe side. Two different paths mean two
---files only on Windows, for two paths on drives of this machine, with one link each, that differ in more than case: a
---share gives a file several names and counts one link, Linux and WSL have bind mounts.
---@param a table?
---@param b table?
---@param path_a string?
---@param path_b string?
---@return boolean?
function M.same_file(a, b, path_a, path_b)
  if not a or not b then return nil end
  if not a.ino or a.ino == 0 or not b.ino or b.ino == 0 then return nil end
  if not M.same(a, b, true) then return false end
  if M.exact(a.ino) then return true end
  if not path_a or not path_b then return nil end
  local real_a, real_b = resolved(path_a, a), resolved(path_b, b)
  if not real_a or not real_b then return nil end
  if real_a == real_b then return true end
  local local_windows = require("filetree.util.platform").is_windows()
    and real_a:match("^%a:[/\\]")
    and real_b:match("^%a:[/\\]")
  if not local_windows or a.nlink ~= 1 or b.nlink ~= 1 then return nil end
  if vim.fn.tolower(real_a) == vim.fn.tolower(real_b) then return nil end
  return false
end

return M
