---@diagnostic disable: need-check-nil, duplicate-set-field
-- TESTS/trash_xdg_fallback_spec.lua -- the Linux trash without gio and trash-put: the XDG trash of this plugin, on a
-- real file system. Whatever goes wrong, the item stays where it is, with its content, and the user is told.
--
-- HOME and XDG_DATA_HOME are folders of the spec, and the tools are hidden: the trash of the user is never touched.
--
--   nvim --clean --headless -u NONE -l TESTS/trash_xdg_fallback_spec.lua

local uv = vim.uv or vim.loop
if uv.os_uname().sysname ~= "Linux" then
  print("n/a  the XDG trash of the plugin is the Linux route")
  return
end

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

local data = t.work .. "/data"
local trash_dir = data .. "/Trash"
vim.env.HOME = t.work .. "/home"
vim.env.XDG_DATA_HOME = data
vim.fn.mkdir(vim.env.HOME, "p")

-- this spec is about plain Linux, also where it runs in WSL
package.loaded["filetree.util.platform"] = setmetatable({
  is_windows = function()
    return false
  end,
  is_wsl = function()
    return false
  end,
  is_mac = function()
    return false
  end,
  is_linux = function()
    return true
  end,
  current = function()
    return "linux"
  end,
}, { __index = require("filetree.util.platform") })
local real_executable = vim.fn.executable
vim.fn.executable = function(name)
  if name == "gio" or name == "trash-put" or name == "trash" then return 0 end
  return real_executable(name)
end

require("filetree.refs").setup({ enabled = false })
local platform = require("filetree.features.fileops.trash.platform")
local undo = require("filetree.features.fileops.trash.undo")
local trash = require("filetree.features.fileops.trash")
trash.setup({ enabled = true, confirm = false }, t.adapter)

local function write(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local fd = assert(uv.fs_open(path, "w", 420))
  assert(uv.fs_write(fd, text, 0))
  uv.fs_close(fd)
end

local function read(path)
  local fd = uv.fs_open(path, "r", 0)
  if not fd then return nil end
  local stat = uv.fs_fstat(fd)
  local text = stat.type == "file" and uv.fs_read(fd, stat.size, 0) or nil
  uv.fs_close(fd)
  return text
end

local function kind(path)
  local stat = uv.fs_lstat(path)
  return stat and stat.type or nil
end

local function names(dir)
  local out = {}
  local handle = uv.fs_scandir(dir)
  while handle do
    local name = uv.fs_scandir_next(handle)
    if not name then break end
    out[#out + 1] = name
  end
  table.sort(out)
  return out
end

local function empty_trash()
  vim.fn.delete(trash_dir, "rf")
  t.said = {}
end

---@param paths string[]
---@return TrashResult[]
local function send(paths)
  local results
  platform.send_batch(paths, function(r)
    results = r
  end)
  assert(vim.wait(5000, function()
    return results ~= nil
  end, 5))
  return results
end

---`d` on `paths`, and wait for the last message of it.
local function delete(paths)
  t.said = {}
  trash.delete_current({ paths = paths })
  vim.wait(1000, function()
    return t.heard("to trash") or t.heard("Trash failed")
  end, 5)
end

local function restore()
  local done, ok, err
  trash.undo_last(function(o, e)
    done, ok, err = true, o, e
  end)
  assert(vim.wait(5000, function()
    return done
  end, 5))
  return ok, err
end

---The item is where it was, and nothing about it is in the trash.
local function refused(name, path, content, says)
  delete({ path })
  t.eq(name .. ": left in place", { kind(path) ~= nil, read(path) }, { true, content })
  t.eq(
    name .. ": the user is told",
    { t.heard("Trash failed"), says == nil or t.heard(says) },
    { true, true }
  )
  t.eq(
    name .. ": nothing in the trash",
    { #names(trash_dir .. "/files"), #names(trash_dir .. "/info") },
    { 0, 0 }
  )
end

-- ── the feature is on ────────────────────────────────────────────────────────

t.eq("without any tool the feature is on", platform.available(), true)
t.eq("... and names its backend", platform.backend_name(), "XDG trash (built in)")

-- ── a file, a folder, and U ──────────────────────────────────────────────────

do
  local file, dir = t.work .. "/p/a b.txt", t.work .. "/p/folder"
  write(file, "A")
  write(dir .. "/sub/inner", "I")
  delete({ file })
  t.eq("a file goes", { kind(file), read(trash_dir .. "/files/a b.txt") }, { nil, "A" })
  t.eq(
    "... with its record",
    read(trash_dir .. "/info/a b.txt.trashinfo"):match("Path=(%S+)"),
    (t.work .. "/p/a%20b.txt")
  )
  delete({ dir })
  t.eq(
    "a folder goes whole",
    { kind(dir), read(trash_dir .. "/files/folder/sub/inner") },
    { nil, "I" }
  )
  t.eq("U brings the folder back", { restore(), read(dir .. "/sub/inner") }, { true, "I" })
  t.eq("... and then the file", { restore(), read(file) }, { true, "A" })
  t.eq("no record stays", #names(trash_dir .. "/info"), 0)
end

-- ── mv is not needed, neither to delete nor for U ────────────────────────────

do
  empty_trash()
  local file = t.work .. "/p/no mv.txt"
  write(file, "N")
  local path_env = vim.env.PATH
  vim.env.PATH = t.work .. "/empty"
  t.eq("no mv on the PATH", real_executable("mv"), 0)
  delete({ file })
  t.eq(
    "without mv the file goes",
    { kind(file), read(trash_dir .. "/files/no mv.txt") },
    { nil, "N" }
  )
  t.eq("... and U brings it back", { restore(), read(file) }, { true, "N" })
  vim.env.PATH = path_env
end

-- ── U when the old place is on another file system by now ────────────────────

do
  empty_trash()
  local shm = uv.fs_stat("/dev/shm")
  local other = shm
    and shm.dev ~= uv.fs_stat(t.work).dev
    and uv.fs_mkdtemp("/dev/shm/ft-xdg-XXXXXX")
  if other then
    local sub = t.work .. "/u/sub"
    write(sub .. "/tree/one", "1")
    write(sub .. "/tree/locked/two", "2")
    delete({ sub .. "/tree" })
    t.eq("deleted on one file system", kind(sub .. "/tree"), nil)
    -- its parent is a link to another file system now
    assert(uv.fs_rmdir(sub))
    assert(uv.fs_symlink(other, sub))
    assert(uv.fs_chmod(trash_dir .. "/files/tree/locked", 365))
    local ok, err = restore()
    t.eq(
      "U through a link that was not there: refused and said",
      { ok, err ~= nil and err:find("symbolic link", 1, true) ~= nil },
      { false, true }
    )
    t.eq("... whole in the trash, with its record", {
      read(trash_dir .. "/files/tree/one"),
      read(trash_dir .. "/files/tree/locked/two"),
      #names(trash_dir .. "/info"),
    }, { "1", "2", 1 })
    t.eq("... nothing was copied there", names(other), {})
    assert(uv.fs_chmod(trash_dir .. "/files/tree/locked", 493))
    assert(uv.fs_unlink(sub))
    vim.fn.mkdir(sub, "p")
    -- a folder that is a mount of another file system by now: the rename says so
    local rename = uv.fs_rename
    uv.fs_rename = function()
      return nil, "EXDEV: cross-device link not permitted", "EXDEV"
    end
    ok, err = restore()
    uv.fs_rename = rename
    t.eq(
      "U to another file system: refused and said",
      { ok, err ~= nil and err:find("another file system", 1, true) ~= nil },
      { false, true }
    )
    t.eq(

      "... and U again, once it is back: restored",
      { restore(), read(sub .. "/tree/locked/two") },
      { true, "2" }
    )
    vim.fn.delete(other, "rf")
  else
    print("n/a  U to another file system: /dev/shm is not one here")
  end
end

-- ── links: the link moves, never what it points at ───────────────────────────

do
  empty_trash()
  local target, targetdir = t.work .. "/l/target", t.work .. "/l/targetdir"
  write(target, "T")
  write(targetdir .. "/x", "X")
  local cases = {
    { "to a file", t.work .. "/l/lf", target },
    { "to a folder, with a slash", t.work .. "/l/ld", targetdir, "/" },
    { "that is broken", t.work .. "/l/lb", t.work .. "/l/nothing" },
  }
  for _, case in ipairs(cases) do
    local what, link, to, slash = case[1], case[2], case[3], case[4] or ""
    assert(uv.fs_symlink(to, link))
    local res = send({ link .. slash })
    t.eq("a link " .. what .. " goes", { res[1].ok, kind(link) }, { true, nil })
    local moved = trash_dir .. "/files/" .. vim.fs.basename(link)
    t.eq("... as a link", { kind(moved), uv.fs_readlink(moved) }, { "link", to })
  end
  t.eq("the targets are untouched", { read(target), read(targetdir .. "/x") }, { "T", "X" })
end

-- ── names ────────────────────────────────────────────────────────────────────

do
  empty_trash()
  local odd = {
    { "with a newline", "two\nlines" },
    { "with blanks around", "  padded  " },
    { "that starts with a dash", "-rf" },
    { "that is not UTF-8", "bad\255\254name" },
    { "with % and $", "100% $HOME ~" },
    { "like a record", "x.trashinfo" },
    { "with what :edit would expand", "%:p #1 <cfile> `id`" },
  }
  for _, case in ipairs(odd) do
    local path = t.work .. "/n/" .. case[2]
    write(path, case[1])
    delete({ path })
    t.eq(
      "a name " .. case[1] .. " goes",
      { kind(path), read(trash_dir .. "/files/" .. case[2]) },
      { nil, case[1] }
    )
    t.eq("... and U brings it back", { restore(), read(path) }, { true, case[1] })
  end

  -- too long for a record beside it: refused, not cut short
  local long = t.work .. "/n/" .. ("x"):rep(250)
  write(long, "long")
  refused("a name too long for a record", long, "long", "no trash record")
end

-- ── nothing in the trash is overwritten ──────────────────────────────────────

do
  empty_trash()
  local a, b, c = t.work .. "/c/a/same", t.work .. "/c/b/same", t.work .. "/c/c/same"
  write(a, "A")
  write(b, "B")
  write(c, "C")
  -- left by something that wrote no record
  write(trash_dir .. "/files/same", "old")
  vim.fn.mkdir(trash_dir .. "/files/same.2", "p")
  local res = send({ a, b, c })
  t.eq("three of one name go", { res[1].ok, res[2].ok, res[3].ok }, { true, true, true })
  t.eq("each under a name of its own, beside what was there", {
    read(trash_dir .. "/files/same"),
    kind(trash_dir .. "/files/same.2"),
    read(trash_dir .. "/files/same.3"),
    read(trash_dir .. "/files/same.4"),
    read(trash_dir .. "/files/same.5"),
  }, { "old", "directory", "A", "B", "C" })
end

-- ── another file system ──────────────────────────────────────────────────────

do
  empty_trash()
  local shm = uv.fs_stat("/dev/shm")
  local other = shm
    and shm.dev ~= uv.fs_stat(t.work).dev
    and uv.fs_mkdtemp("/dev/shm/ft-xdg-XXXXXX")
  if other then
    write(other .. "/far", "F")
    write(other .. "/tree/one", "1")
    write(other .. "/tree/two", "2")
    refused("a file on another file system", other .. "/far", "F", "another file system")
    refused("a folder on another file system", other .. "/tree", nil, "another file system")
    t.eq(
      "... with all that is in it",
      { read(other .. "/tree/one"), read(other .. "/tree/two") },
      { "1", "2" }
    )

    -- copied and then removed, as `mv` does it, this one lost what could be removed and kept the rest
    write(other .. "/mixed/free", "free")
    write(other .. "/mixed/locked/inner", "inner")
    assert(uv.fs_chmod(other .. "/mixed/locked", 365))
    refused("a folder that could only be removed in part", other .. "/mixed", nil)
    t.eq(
      "... whole",
      { read(other .. "/mixed/free"), read(other .. "/mixed/locked/inner") },
      { "free", "inner" }
    )
    assert(uv.fs_chmod(other .. "/mixed/locked", 493))
    vim.fn.delete(other, "rf")
  else
    print("n/a  another file system: /dev/shm is not one here")
  end
end

-- ── permissions ──────────────────────────────────────────────────────────────

if uv.getuid() == 0 then
  print("n/a  permissions: root may do anything")
else
  local function locked(dir, fn)
    assert(uv.fs_chmod(dir, 365)) -- 0555
    fn()
    assert(uv.fs_chmod(dir, 493)) -- 0755
  end
  empty_trash()
  local file = t.work .. "/r/ro/file"
  write(file, "R")
  locked(t.work .. "/r/ro", function()
    refused("in a folder that cannot be written to", file, "R", "EACCES")
  end)
  for _, sub in ipairs({ "files", "info" }) do
    empty_trash()
    vim.fn.mkdir(trash_dir .. "/files", "p")
    vim.fn.mkdir(trash_dir .. "/info", "p")
    locked(trash_dir .. "/" .. sub, function()
      refused("a trash whose " .. sub .. "/ cannot be written to", file, "R", "EACCES")
    end)
  end
  empty_trash()
  vim.env.XDG_DATA_HOME = t.work .. "/r/ro"
  locked(t.work .. "/r/ro", function()
    delete({ file })
    t.eq(
      "a trash that cannot be made: left and said",
      { read(file), t.heard("cannot make") },
      { "R", true }
    )
  end)
  vim.env.XDG_DATA_HOME = data
end

do
  empty_trash()
  local file = t.work .. "/r/blocked"
  write(file, "B")
  write(trash_dir .. "/files", "a file where the folder belongs")
  delete({ file })
  t.eq("files/ is a file: left and said", { read(file), t.heard("cannot make") }, { "B", true })

  -- the disk is full while the record is written
  empty_trash()
  local real_write = uv.fs_write
  uv.fs_write = function()
    return nil, "ENOSPC: no space left on device", "ENOSPC"
  end
  delete({ file })
  uv.fs_write = real_write
  t.eq("no record written: left and said", { read(file), t.heard("ENOSPC") }, { "B", true })
  t.eq(
    "... and no half record stays",
    { #names(trash_dir .. "/files"), #names(trash_dir .. "/info") },
    { 0, 0 }
  )
end

-- ── XDG_DATA_HOME ────────────────────────────────────────────────────────────

do
  local home_trash = vim.env.HOME .. "/.local/share/Trash"
  local cwd = t.work .. "/cwd"
  vim.fn.mkdir(cwd, "p")
  local before = uv.cwd()
  uv.chdir(cwd)
  for _, value in ipairs({ "relative/data", "" }) do
    vim.fn.delete(home_trash, "rf")
    vim.env.XDG_DATA_HOME = value
    local file = t.work .. "/x/file"
    write(file, "X")
    local res = send({ file })
    t.eq(
      ("XDG_DATA_HOME=%q is ignored"):format(value),
      { res[1].ok, read(home_trash .. "/files/file"), names(cwd) },
      { true, "X", {} }
    )
  end
  vim.fn.delete(home_trash, "rf")
  local file = t.work .. "/x/file"
  write(file, "X")
  local home = vim.env.HOME
  vim.env.XDG_DATA_HOME, vim.env.HOME = "", "relative"
  local res = send({ file })
  vim.env.HOME = home
  t.eq("no absolute home at all: left", { res[1].ok, read(file), names(cwd) }, { false, "X", {} })
  uv.chdir(before)
  vim.env.XDG_DATA_HOME = data
end

-- ── the trash itself ─────────────────────────────────────────────────────────

do
  empty_trash()
  local keep = t.work .. "/t/keep"
  write(keep, "K")
  send({ keep })
  local inside = trash_dir .. "/files/keep"
  local record = read(trash_dir .. "/info/keep.trashinfo")
  local alias = t.work .. "/alias"
  assert(uv.fs_symlink(data, alias))
  local cases = {
    { "the trash", trash_dir, "it is the trash or lies in it" },
    { "its files/", trash_dir .. "/files", "lies in it" },
    { "its info/", trash_dir .. "/info", "lies in it" },
    { "an item in it", inside, "lies in it" },
    { "it through a linked folder", alias .. "/Trash/info", "lies in it" },
    { "its parent", data, "the trash lies in it" },
    { "a folder far above it", t.work, "the trash lies in it" },
  }
  for _, case in ipairs(cases) do
    delete({ case[2] })
    t.eq(case[1] .. ": left and said", { kind(case[2]) ~= nil, t.heard(case[3]) }, { true, true })
  end
  t.eq(
    "the trash is as it was",
    { read(inside), read(trash_dir .. "/info/keep.trashinfo"), names(trash_dir) },
    { "K", record, { "files", "info" } }
  )

  -- the trash does not exist yet, and its parent is to go: nothing is made in there
  vim.env.XDG_DATA_HOME = t.work .. "/fresh/data"
  write(t.work .. "/fresh/data/own", "O")
  delete({ t.work .. "/fresh/data" })
  t.eq(
    "no trash yet: the parent stays as it was",
    { names(t.work .. "/fresh/data"), t.heard("the trash lies in it") },
    { { "own" }, true }
  )
  vim.env.XDG_DATA_HOME = data

  -- a link that points at the trash is only a link
  local link = t.work .. "/to-trash"
  assert(uv.fs_symlink(trash_dir, link))
  local res = send({ link })
  t.eq(
    "a link to the trash goes itself",
    { res[1].ok, kind(link), read(inside) },
    { true, nil, "K" }
  )
end

-- ── mount points ─────────────────────────────────────────────────────────────

-- nothing is mounted: the list the plugin reads is one of the spec
do
  local xdg = require("filetree.features.fileops.trash.xdg")
  local real_list, list = xdg.MOUNTINFO, t.work .. "/mountinfo"
  xdg.MOUNTINFO = list

  ---A line of /proc/self/mountinfo for each of `points`, written as the kernel writes them.
  local function mounted(points)
    local lines = { "22 1 8:2 / / rw,relatime shared:1 - ext4 /dev/sda2 rw", "not a line" }
    for i, point in ipairs(points) do
      local escaped = point:gsub("[ \t\n\\]", function(c)
        return ("\\%03o"):format(c:byte())
      end)
      lines[#lines + 1] = ("%d 22 0:%d / %s rw shared:2 - tmpfs tmpfs rw"):format(
        30 + i,
        i,
        escaped
      )
    end
    write(list, table.concat(lines, "\n") .. "\n")
  end

  local root = t.work .. "/mnt"

  empty_trash()
  write(root .. "/point/data", "D")
  mounted({ root .. "/point" })
  refused("a mount point", root .. "/point", nil, "it is a mount point")
  t.eq("... its data too", read(root .. "/point/data"), "D")

  write(root .. "/bound", "B")
  mounted({ root .. "/bound" })
  refused("a file that is a mount point", root .. "/bound", "B", "it is a mount point")

  write(root .. "/outer/in/deep/data", "D")
  mounted({ root .. "/outer/in/deep" })
  refused("a folder with a mount below it", root .. "/outer", nil, "mounted below it")
  t.eq("... its data too", read(root .. "/outer/in/deep/data"), "D")

  for _, name in ipairs({
    "with blank",
    "with\ttab",
    "with\nnewline",
    "with\\backslash",
    "lit\\040",
  }) do
    write(root .. "/" .. name .. "/data", "D")
    mounted({ root .. "/" .. name })
    refused(
      ("a mount point named %q"):format(name),
      root .. "/" .. name,
      nil,
      "it is a mount point"
    )
  end

  -- the list has real paths, the tree may come through a link
  write(root .. "/real/dir/sub/data", "D")
  assert(uv.fs_symlink(root .. "/real", root .. "/alias"))
  mounted({ root .. "/real/dir/sub" })
  refused("a mount below a folder reached by a link", root .. "/alias/dir", nil, "mounted below it")
  refused("a mount point reached by a link", root .. "/alias/dir/sub", nil, "it is a mount point")

  -- a link is only a link
  write(root .. "/target/data", "D")
  assert(uv.fs_symlink(root .. "/target", root .. "/to-point"))
  mounted({ root .. "/target", root .. "/target/below" })
  local res = send({ root .. "/to-point" })
  t.eq(
    "a link to a mount point goes",
    { res[1].ok, kind(root .. "/to-point"), read(root .. "/target/data") },
    { true, nil, "D" }
  )

  -- a name that only begins like the folder is not below it
  write(root .. "/pre/data", "D")
  mounted({ root .. "/pre-fix", root .. "/prefix/x", t.work .. "/mn" })
  res = send({ root .. "/pre" })
  t.eq("a mount beside it does not hold it", { res[1].ok, kind(root .. "/pre") }, { true, nil })

  -- ── mode = "permanent" ──
  empty_trash()
  trash.setup({ enabled = true, confirm = false, mode = "permanent" }, t.adapter)
  local function for_good(paths)
    t.said = {}
    trash.delete_current({ paths = paths })
    vim.wait(1000, function()
      return t.heard("Permanently deleted")
    end, 5)
  end
  local function kept(name, path, file, says)
    for_good({ path })
    t.eq(
      "for good, " .. name .. ": all stays, and it is said",
      { kind(path) ~= nil, read(file), t.heard("Not deleted, " .. says) },
      { true, "D", true }
    )
  end

  write(root .. "/p/point/data", "D")
  mounted({ root .. "/p/point" })
  kept("a mount point", root .. "/p/point", root .. "/p/point/data", "it is a mount point")
  write(root .. "/p/bound", "D")
  mounted({ root .. "/p/bound" })
  kept("a file that is one", root .. "/p/bound", root .. "/p/bound", "it is a mount point")
  write(root .. "/p/outer/own", "D")
  write(root .. "/p/outer/in/data", "D")
  mounted({ root .. "/p/outer/in" })
  kept("a mount below", root .. "/p/outer", root .. "/p/outer/own", "a file system is mounted")
  t.eq("... the mounted data too", read(root .. "/p/outer/in/data"), "D")
  assert(uv.fs_symlink(root .. "/p/outer", root .. "/p/alias"))
  kept("by a link with a slash", root .. "/p/alias/", root .. "/p/outer/own", "a file system is")
  for_good({ root .. "/p/outer/in", root .. "/p/outer" })
  t.eq(
    "for good, the mount and its folder at once: both stay",
    { read(root .. "/p/outer/in/data"), t.heard("Permanently deleted 0/2") },
    { "D", true }
  )

  write(root .. "/p/target/data", "D")
  assert(uv.fs_symlink(root .. "/p/target", root .. "/p/to-point"))
  mounted({ root .. "/p/target" })
  for_good({ root .. "/p/to-point" })
  t.eq(
    "for good, a link to a mount point: only the link",
    { kind(root .. "/p/to-point"), read(root .. "/p/target/data") },
    { nil, "D" }
  )
  for_good({ root .. "/p/alias" })
  t.eq(
    "... a link to a folder with a mount too",
    { kind(root .. "/p/alias"), read(root .. "/p/outer/in/data") },
    { nil, "D" }
  )
  mounted({ root .. "/p/elsewhere" })
  for_good({ root .. "/p/outer" })
  t.eq("for good, nothing mounted there: deleted", kind(root .. "/p/outer"), nil)
  trash.setup({ enabled = true, confirm = false, mode = "trash" }, t.adapter)

  -- no list: as before
  xdg.MOUNTINFO = t.work .. "/no such list"
  write(root .. "/unlisted/data", "D")
  res = send({ root .. "/unlisted" })
  t.eq("without the list it goes", { res[1].ok, kind(root .. "/unlisted") }, { true, nil })
  xdg.MOUNTINFO = real_list
end

-- ── some go, some do not ─────────────────────────────────────────────────────

do
  empty_trash()
  local one, two = t.work .. "/m/one", t.work .. "/m/two"
  local bad, missing = trash_dir, t.work .. "/m/missing"
  write(one, "1")
  write(two, "2")
  vim.fn.mkdir(trash_dir, "p")
  delete({ one, missing, bad, two })
  t.eq("some go", { kind(one), kind(two), kind(bad) }, { nil, nil, "directory" })
  t.eq(
    "... what failed is named, and the count is right",
    { t.heard("(" .. bad .. ")"), t.heard("path does not exist"), t.heard("Moved 2/4 to trash") },
    { true, true, true }
  )
  local first, second = restore(), restore()
  t.eq("U brings both back", { first, second, read(one), read(two) }, { true, true, "1", "2" })
  t.eq("... and has no entry for the others", #undo.history(), 0)

  -- a folder and a file in it, sent as they are: the second is simply not there any more
  local res = send({ t.work .. "/m", one })
  t.eq(
    "a folder, then a file in it",
    { res[1].ok, res[2].ok, read(trash_dir .. "/files/m/one") },
    { true, false, "1" }
  )
  t.eq("... one record", names(trash_dir .. "/info"), { "m.trashinfo" })
end

t.finish("trash_xdg_fallback_spec")
