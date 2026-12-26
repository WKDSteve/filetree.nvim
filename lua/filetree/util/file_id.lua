---@module 'filetree.util.file_id'
--- Whether two stats are of one file. A file number above 2^53 (usual on NTFS) is rounded in Lua, and two files
--- created one after the other can then read the same. Different numbers still prove two files.

local M = {}

local EXACT = 2 ^ 53

---@param a { sec: integer, nsec: integer }?
---@param b { sec: integer, nsec: integer }?
---@return boolean
local function same_time(a, b)
  if not a or not b then return a == b end
  return a.sec == b.sec and a.nsec == b.nsec
end

---Above 2^53 the size and the modification time have to agree as well, and both, read at once, the creation and the
---change time. Not after a move: it changes the change time, and on NTFS a file moved to a name that was in use
---seconds before gets the creation time of that one.
---@param a table  A stat, or what was kept of one: `dev`, `ino`, `size`, `mtime`, `birthtime`, `ctime`.
---@param b table
---@param at_once boolean?  Both were read just now, and nothing moved in between.
---@return boolean  false also without a number (0, nil): nothing is proven then.
function M.same(a, b, at_once)
  if not a.ino or a.ino == 0 or a.dev ~= b.dev or a.ino ~= b.ino then return false end
  -- a number with its highest bit set (NTFS) can arrive negative
  if math.abs(a.ino) < EXACT then return true end
  return a.size == b.size
    and same_time(a.mtime, b.mtime)
    and (not at_once or (same_time(a.birthtime, b.birthtime) and same_time(a.ctime, b.ctime)))
end

return M
