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

-- two paths: above 2^53 they decide, on Windows and on drives of this machine
do
  local uv = vim.uv or vim.loop
  local platform = require("filetree.util.platform")
  local real, real_windows = uv.fs_realpath, platform.is_windows
  local windows = true
  platform.is_windows = function()
    return windows
  end
  uv.fs_realpath = function(path)
    return path ~= "C:/gone" and path or nil
  end
  local one, two = stat(big, { nlink = 1 }), stat(big, { nlink = 2 })
  local function told(path_a, b, path_b)
    return file_id.same_file(one, b, path_a, path_b)
  end
  t.eq("one path", told("C:/a", one, "C:/a"), true)
  t.eq("two local paths, one link each: two files", told("C:/a", one, "C:/b"), false)
  t.eq("more links: not to be told", told("C:/a", two, "C:/b"), nil)
  t.eq("only the case differs: not to be told", told("C:/a", one, "C:/A"), nil)
  t.eq("a share: not to be told", told("\\\\host\\share\\a", one, "C:/b"), nil)
  t.eq("a path that does not resolve", told("C:/gone", one, "C:/b"), nil)
  t.eq("no paths", file_id.same_file(one, one), nil)
  t.eq("no number", file_id.same_file(stat(0), stat(0), "C:/a", "C:/a"), nil)
  t.eq(
    "another size: written between the looks?",
    told("C:/a", stat(big, { size = 4 }), "C:/b"),
    nil
  )
  t.eq("another time of writing, too", told("C:/a", stat(big, { mtime = later }), "C:/b"), nil)
  t.eq(
    "another creation time is another file",
    told("C:/a", stat(big, { birthtime = later }), "C:/b"),
    false
  )
  t.eq("another device", told("C:/a", stat(big, { dev = 2 }), "C:/b"), false)
  t.eq("an exact number needs no path", file_id.same_file(stat(7), stat(7)), true)
  local link = stat(big, { nlink = 1, type = "link" })
  t.eq("a link keeps its name", file_id.same_file(link, link, "C:/d/l", "C:/d/m"), false)
  windows = false
  t.eq("Linux and WSL have bind mounts: not to be told", told("C:/a", one, "C:/b"), nil)
  uv.fs_realpath, platform.is_windows = real, real_windows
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
uv.fs_scandir = function()
  return nil
end
t.eq(
  "a folder that cannot be listed: cannot be told",
  case_clash.same_file("/x/README", "/x/readme"),
  nil
)
do
  local landed = require("filetree.util.conflict").landed()
  landed.add("/x/README")
  t.eq("... and a batch counts the second name as written", landed.has("/x/readme"), true)
end
-- two names of one file (a hard link), or a file system without numbers: the listing still decides
uv.fs_scandir = function()
  return { at = 0 }
end
listed = { "README", "readme" }
for label, ino in pairs({ ["two hard links"] = 7, ["no file numbers"] = 0 }) do
  seen = { ["/x/README"] = stat(ino), ["/x/readme"] = stat(ino) }
  t.eq(label .. ", both listed: two entries", case_clash.same_file("/x/README", "/x/readme"), false)
end
-- Foo/x and foo/X: two folders that read under one number, and each lists its own name only
local dirs = { ["/x"] = { "Foo", "foo" }, ["/x/Foo"] = { "x" }, ["/x/foo"] = { "X" } }
local folder = stat(big, { type = "directory" })
seen = {
  ["/x/Foo"] = folder,
  ["/x/foo"] = folder,
  ["/x/Foo/x"] = stat(big),
  ["/x/foo/X"] = stat(big),
}
uv.fs_scandir = function(dir)
  listed = dirs[dir] or {}
  return { at = 0 }
end
t.eq(
  "folder and name differ in case: two folders",
  case_clash.same_file("/x/Foo/x", "/x/foo/X"),
  false
)
uv.fs_lstat, uv.fs_scandir, uv.fs_scandir_next = real_lstat, real_scandir, real_next

t.finish("file_id_spec")
