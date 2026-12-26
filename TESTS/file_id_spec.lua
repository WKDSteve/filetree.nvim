-- TESTS/file_id_spec.lua -- a file number above 2^53 is rounded in Lua: equal numbers there are no proof that two
-- stats are of one file (`filetree.util.file_id`), and a rename that only changes the case must not replace another
-- file because of it.
--
--   nvim --clean --headless -u NONE -l TESTS/file_id_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

local file_id = require("filetree.util.file_id")

---@param ino number
---@param over table?
local function stat(ino, over)
  local at = { sec = 1, nsec = 0 }
  return vim.tbl_extend(
    "force",
    { type = "file", dev = 1, ino = ino, size = 3, mtime = at, birthtime = at, ctime = at },
    over or {}
  )
end
local later = { sec = 1, nsec = 100 }
local big = 2 ^ 60

t.eq("small numbers decide alone", file_id.same(stat(7), stat(7, { size = 9 })), true)
t.eq(
  "a negative large number is as rounded",
  file_id.same(stat(-big), stat(-big, { size = 4 })),
  false
)
t.eq("... and the same when all agrees", file_id.same(stat(-big), stat(-big), true), true)
t.eq("no number proves nothing", file_id.same(stat(0), stat(0)), false)
local bare = stat(7)
bare.ino = nil
t.eq("... nor does a missing one", file_id.same(bare, bare), false)
t.eq("different numbers are two files", file_id.same(stat(7), stat(8)), false)
t.eq("another device", file_id.same(stat(big), stat(big, { dev = 2 })), false)
t.eq("large and all alike", file_id.same(stat(big), stat(big), true), true)
t.eq("large, another size", file_id.same(stat(big), stat(big, { size = 4 })), false)
t.eq("large, written later", file_id.same(stat(big), stat(big, { mtime = later })), false)
t.eq("large, made later", file_id.same(stat(big), stat(big, { birthtime = later }), true), false)
-- NTFS hands the creation time of an earlier file of that name to one that is moved there
t.eq("... which a move does, too", file_id.same(stat(big), stat(big, { birthtime = later })), true)
t.eq("large, changed later", file_id.same(stat(big), stat(big, { ctime = later }), true), false)
t.eq("... which a rename does, too", file_id.same(stat(big), stat(big, { ctime = later })), true)

-- two paths: above 2^53 they decide, as far as they can
do
  local uv = vim.uv or vim.loop
  local real = uv.fs_realpath
  uv.fs_realpath = function(path)
    return path
  end
  local one, two = stat(big, { nlink = 1 }), stat(big, { nlink = 2 })
  t.eq("one path", file_id.at_paths("/a", one, "/a", one), true)
  t.eq("two paths, one link each: two files", file_id.at_paths("/a", one, "/b", one), false)
  t.eq("two paths, more links: not to be told", file_id.at_paths("/a", one, "/b", two), nil)
  t.eq("only the case differs: not to be told", file_id.at_paths("/a", one, "/A", one), nil)
  t.eq("an exact number needs no path", file_id.at_paths("/a", stat(7), "/b", stat(7)), true)
  uv.fs_realpath = real
end

-- README and readme in a folder that tells them apart
local uv = vim.uv or vim.loop
local real_lstat = uv.fs_lstat
local seen = { ["/x/README"] = stat(big), ["/x/readme"] = stat(big, { size = 4 }) }
uv.fs_lstat = function(path)
  return seen[path]
end
local case_clash = require("filetree.util.case_clash")
t.eq("two entries under one number", case_clash.same_file("/x/README", "/x/readme"), false)
seen["/x/readme"] = stat(big)
local real_scandir, real_next = uv.fs_scandir, uv.fs_scandir_next
local listed ---@type string[]
uv.fs_scandir = function()
  return { at = 0 }
end
uv.fs_scandir_next = function(scan)
  scan.at = scan.at + 1
  return listed[scan.at]
end
listed = { "readme" }
t.eq("one entry, two spellings", case_clash.same_file("/x/README", "/x/readme"), true)
listed = { "README", "readme" }
t.eq("two entries that agree in everything", case_clash.same_file("/x/README", "/x/readme"), false)
uv.fs_lstat, uv.fs_scandir, uv.fs_scandir_next = real_lstat, real_scandir, real_next

t.finish("file_id_spec")
