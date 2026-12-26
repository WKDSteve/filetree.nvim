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

---Above 2^53 this only tells files apart, `true` is no proof; with two paths ask `M.at_paths`.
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

---Whether two paths, both read just now with `fs_stat` (links followed), are one file. Above 2^53 the paths decide: a
---file with one link has one path. nil when that cannot be told (a path does not resolve, the two differ in case
---only, or one of them has more links): the caller takes its safe side.
---@param path_a string
---@param a table
---@param path_b string
---@param b table
---@return boolean?
function M.at_paths(path_a, a, path_b, b)
  if not M.same(a, b, true) then return false end
  if M.exact(a.ino) then return true end
  local uv = vim.uv or vim.loop
  local real_a, real_b = uv.fs_realpath(path_a), uv.fs_realpath(path_b)
  if not real_a or not real_b then return nil end
  if real_a == real_b then return true end
  -- WSL and macOS keep the case that was asked for
  if vim.fn.tolower(real_a) == vim.fn.tolower(real_b) then return nil end
  if a.nlink == 1 and b.nlink == 1 then return false end
  return nil
end

return M
