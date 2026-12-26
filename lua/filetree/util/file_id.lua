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

---Where `path` really leads, with `/`. A link keeps its own name: only its folder is resolved, never its target.
---@param path string
---@param is_link boolean
---@param windows boolean
---@return string? resolved
---@return string? name  The name of a link, as given.
local function resolve(path, is_link, windows)
  if path == "" then return nil end
  local uv = vim.uv or vim.loop
  local real, name
  if is_link then
    local dir
    dir, name = (windows and path:gsub("\\", "/") or path):match("^(.*)/([^/]+)/*$")
    local base = dir
      and uv.fs_realpath(dir == "" and "/" or (dir:match("^%a:$") and dir .. "/" or dir))
    real = base and (base:gsub("[/\\]+$", "") .. "/" .. name) or nil
  else
    real = uv.fs_realpath(path)
  end
  if real and windows then real = real:gsub("\\", "/") end
  return real, name
end

---Two paths prove two files only where a file with one name has one path: a local drive of Windows. A share
---reports one name also for a hard link and gives a file several paths, Linux and WSL have bind mounts and drives
---mounted twice, macOS may keep the case as typed.
---@return boolean?
local function by_path(a, b, path_a, path_b)
  local windows = require("filetree.util.platform").is_windows()
  local is_link = a.type == "link"
  local x, name_x = resolve(path_a, is_link, windows)
  local y, name_y = resolve(path_b, is_link, windows)
  if not x or not y then return nil end
  if x == y then return true end
  if not windows or not x:find("^%a:/") or not y:find("^%a:/") then return nil end
  if a.nlink ~= 1 or b.nlink ~= 1 then return nil end
  -- the name of a link is as given: a short name, or a dot or blank at the end, names the same entry
  for _, name in ipairs({ name_x, name_y }) do
    if name:find("~", 1, true) or name:find("[. ]$") then return nil end
  end
  if vim.fn.tolower(x) == vim.fn.tolower(y) then return nil end
  return false
end

---Whether two stats, both read just now, are one file; with the two paths also above 2^53. The call and the rule of
---`lib.nvim.fs.same_file` (to be taken from there later).
---
---true: one file. false: two. nil: cannot be told, and the caller takes its safe side.
---@param a table?
---@param b table?
---@param path_a string?
---@param path_b string?
---@return boolean?
function M.same_file(a, b, path_a, path_b)
  if not a or not b then return nil end
  if a.type ~= b.type or a.dev ~= b.dev then return false end
  -- a file system without file numbers gives 0 for every file
  if not a.ino or a.ino == 0 or not b.ino or b.ino == 0 then return nil end
  -- rounding maps one number to one value: two values are two numbers
  if a.ino ~= b.ino then return false end
  if M.exact(a.ino) then return true end
  local made_a, made_b = a.birthtime, b.birthtime
  if not made_a or not made_b or made_a.sec == 0 or made_b.sec == 0 then return nil end
  if not same_time(made_a, made_b) then return false end
  -- it may have been written between the two looks. Not `ctime` and not `nlink`: a rename and a hard link change them
  if a.size ~= b.size or not same_time(a.mtime, b.mtime) then return nil end
  -- all equal is no proof: files made one after the other can agree in every field
  if not path_a or not path_b then return nil end
  return by_path(a, b, path_a, path_b)
end

return M
