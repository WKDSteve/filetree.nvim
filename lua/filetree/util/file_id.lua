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

---Above 2^53 the size, the modification time and the creation time have to agree as well; none of them would do
---alone (NTFS gives a new file the creation time of one that had its name seconds before).
---@param a table  A stat, or what was kept of one: `dev`, `ino`, `size`, `mtime`, `birthtime`, `ctime`.
---@param b table
---@param at_once boolean?  Both were read just now: the change time has to agree, too. A rename changes it.
---@return boolean
function M.same(a, b, at_once)
  if a.dev ~= b.dev or a.ino ~= b.ino then return false end
  if a.ino < EXACT then return true end
  return a.size == b.size
    and same_time(a.mtime, b.mtime)
    and same_time(a.birthtime, b.birthtime)
    and (not at_once or same_time(a.ctime, b.ctime))
end

return M
