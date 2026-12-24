-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/trash_delete_kept_spec.lua -- `d` on a Windows drive without a Recycle Bin: Windows deletes for good there and
-- reports success. A file comes back and it is said; a folder and a symlink are not sent unless the drive is sure to
-- have a bin. Deleted for good is only what the user says yes to. PowerShell is a stand-in that moves into a folder
-- `bin` or deletes, so this runs on any system and never touches a real trash.
--
--   nvim --clean --headless -u NONE -l TESTS/trash_delete_kept_spec.lua

-- argv as the plugin names it, not the full path it starts: that is planted_program_spec.lua's business
package.loaded["filetree.util.start_argv"] = nil
package.preload["filetree.util.start_argv"] = function()
  return function(argv)
    return argv
  end
end

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

local system = "windows"
local os_is = require("filetree.util.platform")
for _, name in ipairs({ "windows", "mac", "wsl", "linux" }) do
  os_is["is_" .. name] = function()
    return system == name
  end
end
local real_executable = vim.fn.executable
vim.fn.executable = function(name)
  return name == "wslpath" and 1 or real_executable(name)
end

-- What Windows does: `has_bin` is the answer of the drive, "lost" in a name means deleted for good all the same.
local has_bin, claims = true, true
local after_program ---@type fun()?
local scripts = {} ---@type string[]
local wait_for ---@type (fun(done: fun()))?  the program answers when `done` is called
vim.fn.mkdir(t.path("bin"), "p")
local bin_size = 1000
---@param adds_up boolean  the script asks how large the folder is
local function windows_deletes(win_path, drive, size, adds_up)
  local path = (win_path:gsub("\\", "/"))
  size = tonumber(size)
  if adds_up then
    assert(scripts[#scripts]:find("function Test-Fits(", 1, true), "no such function in the script")
    for name, kind in vim.fs.dir(path, { depth = 9 }) do
      if kind == "file" then size = size + vim.uv.fs_stat(path .. "/" .. name).size end
    end
  end
  if drive and (not has_bin or bin_size <= size) then return "no bin" end
  if has_bin and not path:find("lost", 1, true) then
    assert(vim.uv.fs_rename(path, t.path("bin/" .. vim.fs.basename(path))))
  else
    assert(vim.fn.delete(path, "rf") == 0)
  end
end
vim.system = function(argv, _, on_exit)
  local out, code = "", 0
  if argv[1] == "wslpath" then
    out = argv[3]:gsub("/", "\\") .. "\n"
  else
    local script = argv[#argv]
    scripts[#scripts + 1] = script
    local single = script:match("::Delete%a+%('([^']*)'")
    if single then
      local looks, size = script:match("$max = Get%-Bin '(%a)'; if %($max %-le (%d+)")
      local adds_up = script:find(("-or -not (Test-Fits '%s' $max 0)"):format(single), 1, true)
      code = windows_deletes(single, looks, size, adds_up ~= nil) and 3 or 0
      if not claims then code = 1 end
    else
      local results = {}
      for item in script:gmatch("@{Path=[^}]*}") do
        local looks = script:find("Get-Bin $d", 1, true) and item:match("Drive='(%a)'")
        local adds_up = item:find("Folder=$true", 1, true)
          and script:find("$t.Folder -and -not (Test-Fits $t.Path $bins[$d] $t.Long)", 1, true)
        local kept = windows_deletes(
          item:match("Path='([^']*)'"),
          looks,
          item:match("Size=(%d+)"),
          adds_up ~= nil
        )
        results[#results + 1] = kept and { Ok = false, NoBin = true } or { Ok = claims }
      end
      out = vim.json.encode(results)
    end
    if after_program then after_program() end
  end
  local function done()
    on_exit({ code = code, signal = 0, stdout = out, stderr = "" })
  end
  if wait_for then
    wait_for(done)
  else
    done()
  end
  return {}
end

local meanwhile ---@type fun()?  while the question is open
-- the real question: trash_question_keys_spec.lua
local asked = {} ---@type { question: string, word: string }[]
package.loaded["filetree.util.confirm_typed"] = function(question, word, cb)
  asked[#asked + 1] = { question = question, word = word }
  if meanwhile then meanwhile() end
  cb(t.answer == "Delete for good")
end
local someone = true
vim.api.nvim_list_uis = function()
  return someone and { {} } or {}
end

local guard = require("filetree.features.fileops.trash.guard")
local undo = require("filetree.features.fileops.trash.undo")
local trash = require("filetree.features.fileops.trash")
local real_drive_of = guard.drive_of
local drive = "C" ---@type string?
guard.drive_of = function()
  return drive
end
local real_counts = guard.counts_links
guard.counts_links = function()
  return system == "windows" -- a drive of this machine; WSL and the network: below
end
trash.setup({ enabled = true, confirm = false }, t.adapter)

---Delete `names` in the tree; what became of it.
local function delete(names)
  asked, scripts, t.said = {}, {}, {}
  local finished, before = false, #undo.history()
  trash.delete_current({ paths = vim.tbl_map(t.path, names) })
  vim.wait(5000, function()
    finished = t.heard("to trash") -- the closing line
    return finished
  end, 5)
  assert(finished, "no closing line")
  return {
    asked = #asked,
    left = vim.tbl_filter(function(name)
      return vim.uv.fs_lstat(t.path(name)) ~= nil
    end, names),
    undo = #undo.history() - before,
  }
end
---Nothing but `names` lies in the folder: no second link is left behind.
local function only(folder, names)
  t.eq("... nothing else is left there", t.ls(folder), names)
end

-- ── one file ──────────────────────────────────────────────────────────────────
t.put("a/x", { "X" })
t.eq("a file with a bin: deleted, one undo", delete({ "a/x" }), { asked = 0, left = {}, undo = 1 })
t.eq("... it is in the bin", t.cat("bin/x"), "X")
t.eq("... as the only link", vim.uv.fs_lstat(t.path("bin/x")).nlink, 1)
only("a", {})
t.eq("... the drive was not looked at", scripts[1]:find("Get-Bin", 1, true), nil)

t.put("a/x", { "X" })
has_bin = false
t.answer = "Cancel"
t.eq(
  "no bin, cancelled: the file is back",
  delete({ "a/x" }),
  { asked = 1, left = { "a/x" }, undo = 0 }
)
t.eq("... whole", t.cat("a/x"), "X")
only("a", { "x" })
t.eq("... it is said why", t.heard("there is no trash for it"), true)
t.eq("... the word to type", asked[1].word, "delete")
t.eq("... the question names the file", asked[1].question:find("a/x", 1, true) ~= nil, true)

someone = false
t.answer = "Delete for good"
t.eq("nobody to ask: refused", delete({ "a/x" }), { asked = 0, left = { "a/x" }, undo = 0 })
t.eq("... and it is said why", t.heard("there is no trash for it"), true)
someone = true
t.eq("agreed: gone, nothing to undo", delete({ "a/x" }), { asked = 1, left = {}, undo = 0 })
only("a", {})
t.eq("... and it is not called trashed", t.heard("0/1 to trash, 1 deleted without it"), true)

-- ── `d` again while the program runs ─────────────────────────────────────────
t.put("a/x", { "X" })
t.answer = "Cancel"
local go
wait_for = function(done)
  go = done
end
scripts = {}
trash.delete_current({ paths = { t.path("a/x") } })
local link = t.ls("a")[1]
t.eq("a second link while the program runs", link:find("^x%.keep%-") ~= nil, true)
for _, again in ipairs({ "a/x", "a/" .. link, "a" }) do
  t.said = {}
  trash.delete_current({ paths = { t.path(again) } })
  t.eq("`d` again on " .. again:gsub("%-.*", "") .. ": refused", #scripts, 1)
end
trash.delete_current({ paths = { t.path("a/" .. link), t.path("a") } })
t.eq("... several, too", #scripts, 1)
wait_for = nil
go()
vim.wait(5000, function()
  return t.cat("a/x") ~= nil
end, 5)
only("a", { "x" })
vim.fn.delete(t.path("a"), "rf")

-- ── leaving Neovim while the program runs ─────────────────────────────────────
has_bin = true
t.put("a/x", { "X" })
wait_for = function(done)
  vim.defer_fn(done, 50)
end
trash.delete_current({ paths = { t.path("a/x") } })
wait_for = nil
vim.api.nvim_exec_autocmds("VimLeavePre", { group = "FiletreeTrashGuard" })
t.eq("leaving waits: no second link stays behind", t.ls("a"), {})
vim.api.nvim_del_augroup_by_name("FiletreeTrashGuard")
vim.fn.delete(t.path("bin/x"))

-- ── a name Windows reads as another one ───────────────────────────────────────
t.put("a/x", { "X" })
scripts = {}
for _, name in ipairs({ "a/x.", "a/x ", "a./x" }) do
  local said ---@type TrashResult[]
  guard.send({ t.path(name) }, function(results)
    said = results
  end)
  t.eq("not sent: " .. name, (said[1].err or ""):find("as another one", 1, true) ~= nil, true)
end
t.eq("... no program, the item beside it is still there", { #scripts, t.cat("a/x") }, { 0, "X" })
vim.fn.delete(t.path("a"), "rf")

-- ── what the program says does not count ──────────────────────────────────────
has_bin, claims = true, false
vim.fn.delete(t.path("bin/x"))
t.put("a/x", { "X" })
t.eq("a failure reported for a file in the bin", delete({ "a/x" }).undo, 1)
claims, has_bin = true, false
t.put("a/x", { "OLD" })
after_program = function()
  after_program = nil
  t.put("a/x", { "NEW" })
end
t.eq("something new lies at the place: no question", delete({ "a/x" }).asked, 0)
local names = t.ls("a")
t.eq("... both are there", { #names, t.cat("a/x"), t.cat("a/" .. names[2]) }, { 2, "NEW", "OLD" })
t.eq("... the message says where", t.heard(names[2]), true)
vim.fn.delete(t.path("a"), "rf")

-- ── several ───────────────────────────────────────────────────────────────────
has_bin = true
t.answer = "Cancel"
t.put("b/kept", { "K" })
t.put("b/lost", { "L" })
t.put("b/lost2", { "M" })
t.put("b/dir/in", { "" })
t.eq(
  "several: only what has no bin comes back, one question",
  delete({ "b/lost", "b/kept", "b/dir", "b/lost2" }),
  { asked = 1, left = { "b/lost", "b/lost2" }, undo = 2 }
)
only("b", { "lost", "lost2" })
t.eq("... whole", { t.cat("b/lost"), t.cat("b/lost2") }, { "L", "M" })
t.eq("... one program for all", #scripts, 1)
t.eq(
  "... the drive is looked at for the folder only",
  select(2, scripts[1]:gsub("Drive='C'", "")),
  1
)
t.answer = "Delete for good"
t.eq("several, agreed", delete({ "b/lost", "b/lost2" }), { asked = 1, left = {}, undo = 0 })
t.eq("... and counted apart", t.heard("0/2 to trash, 2 deleted without it"), true)

vim.fn.delete(t.path("bin"), "rf")
vim.fn.mkdir(t.path("bin"), "p")
t.put("b/one", { "1" })
assert(vim.uv.fs_link(t.path("b/one"), t.path("b/two")))
t.eq(
  "two links of one file, both in the bin",
  delete({ "b/one", "b/two" }),
  { asked = 0, left = {}, undo = 2 }
)
has_bin, t.answer = false, "Cancel"
t.put("b/one", { "1" })
assert(vim.uv.fs_link(t.path("b/one"), t.path("b/two")))
t.eq("... and both lost", delete({ "b/one", "b/two" }).left, { "b/one", "b/two" })
only("b", { "one", "two" })

-- ── a folder and a symlink ────────────────────────────────────────────────────
t.put("c/dir/in", { "IN" })
local items = { "c/dir" }
if vim.uv.fs_symlink(t.path("c/dir/in"), t.path("c/link")) then items[2] = "c/link" end
for _, name in ipairs(items) do
  has_bin, drive = false, "C"
  t.answer = "Cancel"
  local kept = { asked = 1, left = { name }, undo = 0 }
  t.eq(name .. ": the drive has no bin, it stays", delete({ name }), kept)
  drive = nil
  t.eq(name .. ": nobody knows the drive, it stays", delete({ name }), kept)
  t.eq("... no program is started", #scripts, 0)
  t.eq("... it is said why", t.heard("not certain that there is a trash"), true)
  someone = false
  t.eq(name .. ": nobody to ask", delete({ name }).left, { name })
  t.eq("... no program is started", #scripts, 0)
  someone = true
end
t.eq("both at once: one question", delete(items).asked, 1)
drive = "C"
t.eq("... also when the script finds out", delete(items), { asked = 1, left = items, undo = 0 })
t.eq("... the folder is whole", t.cat("c/dir/in"), "IN")
t.answer = "Delete for good"
t.eq("agreed", delete({ items[#items] }), { asked = 1, left = {}, undo = 0 })
t.eq("... a symlink only as such", #items == 1 or t.cat("c/dir/in") == "IN", true)
t.put("c/dir/in", { "IN" })
has_bin = true
t.eq("a fixed drive: no question", delete({ "c/dir" }), { asked = 0, left = {}, undo = 1 })
t.eq("... the script asked for the drive", scripts[1]:find("Get-Bin 'C'", 1, true) ~= nil, true)
t.eq("... without a double quote", scripts[1]:find('"', 1, true), nil)
-- PowerShell runs on Windows only: here it is the text that is held to "in doubt, no bin"
local get_bin = scripts[1]:match("^.-function Get%-Bin.-return %$max } catch { return 0 } }; ")
t.eq("... every failure in it is a no", select(2, (get_bin or ""):gsub("catch", "")), 1)
t.eq("... one way to a yes, the last", select(2, (get_bin or ""):gsub("return %$max", "")), 1)
t.eq(
  "... no error is passed over",
  (get_bin or "SilentlyContinue"):find("SilentlyContinue", 1, true),
  nil
)
t.eq(
  "... a volume that cannot be named is a no",
  (get_bin or ""):find("$LASTEXITCODE -ne 0 -or $volume -notmatch", 1, true) ~= nil,
  true
)
local fits = scripts[1]:match(
  "function Test%-Fits.-return $sum %-lt $max } catch { return $false } }; "
) or ""
t.eq("... the size of a folder: what cannot be read is too large", fits ~= "", true)
t.eq("... a linked folder is not followed", fits:find("-or -not $e.LinkType", 1, true) ~= nil, true)
t.eq(
  "... it stops at the limit",
  fits:find("if ($sum -ge $max) { return $false }", 1, true) ~= nil,
  true
)
-- Windows deletes a folder for good when a file in it has a path of 260 characters (for real: the sheet trash-real)
t.eq(
  "... a path that is too long for the bin is a no",
  fits:find("if ($e.FullName.Length + $long -ge 260) { return $false }", 1, true) ~= nil,
  true
)
t.eq("... that of the item, too", scripts[1]:find("'.Length + 0 -ge 260", 1, true) ~= nil, true)

-- a folder larger than the bin
t.answer = "Cancel"
t.put("c/big/a/in", { ("x"):rep(600) })
t.put("c/big/b", { ("x"):rep(600) })
t.put("c/small/in", { ("x"):rep(600) })
t.eq(
  "a folder larger than the bin stays",
  delete({ "c/big" }),
  { asked = 1, left = { "c/big" }, undo = 0 }
)
t.eq(
  "... of several only that one",
  delete({ "c/small", "c/big" }),
  { asked = 1, left = { "c/big" }, undo = 1 }
)
t.eq("... one program for all", #scripts, 1)
t.eq(
  "... a path that is too long is a no here, too",
  scripts[1]:find("$t.Path.Length + $t.Long -ge 260", 1, true) ~= nil,
  true
)
t.eq("... whole", { t.cat("c/big/a/in"), t.cat("c/big/b") }, { ("x"):rep(600), ("x"):rep(600) })
if #items == 2 then
  assert(vim.uv.fs_symlink(t.path("c/big"), t.path("c/to-big")))
  t.eq("a link to it is small", delete({ "c/to-big" }), { asked = 0, left = {}, undo = 1 })
end

-- it takes long
trash.SLOW_MS = 20
wait_for = function(done)
  vim.defer_fn(done, 150)
end
t.put("h/slow", { "" })
delete({ "h/slow" })
t.eq("a slow one: it is said", t.heard("still deleting slow"), true)
wait_for = nil
t.put("h/quick", { "" })
delete({ "h/quick" })
vim.wait(100)
t.eq("a quick one: not", t.heard("still deleting"), false)
trash.SLOW_MS = 2000

-- a file system without hard links: a file is no safer than a folder
local real_link = vim.uv.fs_link
vim.uv.fs_link = function()
  return nil, "ENOTSUP"
end
drive, has_bin, t.answer = nil, false, "Cancel"
t.put("c/x", { "X" })
t.eq("no hard links: the file stays", delete({ "c/x" }), { asked = 1, left = { "c/x" }, undo = 0 })
t.eq("... no program is started", #scripts, 0)
vim.uv.fs_link = real_link

-- ── something else lies there when the yes comes ──────────────────────────────
drive, t.answer = "C", "Delete for good"
---`change` happens to `f/x` while the question about it is open; the rest of `f/x` is `left`.
local function changed(name, change, left)
  vim.fn.delete(t.path("f"), "rf")
  t.put("f/x", { "X" })
  meanwhile = function()
    meanwhile = nil
    change()
  end
  t.eq(name .. ": not deleted", delete({ "f/x" }), { asked = 1, left = { "f/x" }, undo = 0 })
  t.eq("... whole", left(), true)
  t.eq("... it is said why", t.heard("not what the question was about"), true)
end
local x = t.path("f/x")
-- the change time moves with the number of links (NTFS does that): `identity` is read once the second link of the
-- delete is gone, and two names of one file do not take each other for something else
do
  local real, dir = vim.uv.fs_lstat, t.path("h")
  vim.uv.fs_lstat = function(path, ...)
    local s = real(path, ...)
    if s and s.type == "file" and path:sub(1, #dir) == dir then
      s.ctime = { sec = s.nlink, nsec = 0 }
    end
    return s
  end
  t.put("h/one", { "1" })
  t.eq(
    "the second link is gone before the file is looked at",
    delete({ "h/one" }),
    { asked = 1, left = {}, undo = 0 }
  )
  t.put("h/a", { "H" })
  assert(vim.uv.fs_link(t.path("h/a"), t.path("h/b")))
  t.eq(
    "two names of one file: both go",
    delete({ "h/a", "h/b" }),
    { asked = 1, left = {}, undo = 0 }
  )
  vim.uv.fs_lstat = real
end

-- two files whose numbers above 2^53 read as one, the second with the size, the mtime and (as NTFS does for a name
-- used again) the creation time of the first: only the change time tells them apart
do
  local real = vim.uv.fs_lstat
  local t1 = { sec = 1, nsec = 0 }
  vim.uv.fs_lstat = function(path, ...)
    local s = real(path, ...)
    if s and s.type == "file" and path:sub(1, #x) == x then
      s.ctime = { sec = t.cat("f/x") == "X" and 2 or 3, nsec = 0 }
      s.ino, s.size, s.mtime, s.birthtime = 2 ^ 60, 1, t1, t1
    end
    return s
  end
  changed("another file under the same number", function()
    assert(vim.uv.fs_unlink(x))
    t.put("f/x", { "Y" })
  end, function()
    return t.cat("f/x") == "Y"
  end)
  vim.uv.fs_lstat = real
end
changed("a folder", function()
  assert(vim.uv.fs_unlink(x))
  t.put("f/x/in", { "IN" })
end, function()
  return t.cat("f/x/in") == "IN"
end)
changed("another file", function()
  t.put("f/y", { "X" })
  assert(vim.uv.fs_rename(t.path("f/y"), x))
end, function()
  return t.cat("f/x") == "X"
end)
changed("the file, written to", function()
  t.put("f/x", { "XY" })
end, function()
  return t.cat("f/x") == "XY"
end)
changed("the file, written to in the same length", function()
  t.put("f/x", { "Y" })
  assert(vim.uv.fs_utime(x, 1000, 1000))
end, function()
  return t.cat("f/x") == "Y"
end)
-- nobody knows the drive: a yes goes to the trash program once more
drive = nil
t.put("f/dir/in", { "IN" })
meanwhile = function()
  meanwhile = nil
  assert(vim.uv.fs_rename(t.path("f/dir"), t.path("f/old")))
  t.put("f/dir/in", { "NEW" })
end
t.eq("a folder, another one there", delete({ "f/dir" }).left, { "f/dir" })
t.eq("... the program is not started", #scripts, 0)
meanwhile = function()
  meanwhile = nil
  vim.fn.delete(t.path("f/dir"), "rf")
end
delete({ "f/dir" })
t.eq("nothing there any more: the program is not started", #scripts, 0)

-- ── from WSL ──────────────────────────────────────────────────────────────────
system, t.answer = "wsl", "Cancel"
local platform = require("filetree.features.fileops.trash.platform")
local real_side = platform.wsl_windows_side
platform.wsl_windows_side = function()
  return true
end
drive = "C"
t.put("d/x", { "X" })
t.put("d/y", { "Y" })
t.put("d/folder/in", { "" })
t.eq("WSL: the file is back", delete({ "d/x" }), { asked = 1, left = { "d/x" }, undo = 0 })
local all = { "d/folder", "d/x", "d/y" }
t.eq("WSL: several, a folder too", delete(all), { asked = 1, left = all, undo = 0 })
only("d", { "folder", "x", "y" })
has_bin = true
t.eq("WSL: with a bin", delete(all), { asked = 0, left = {}, undo = 3 })
has_bin = true
bin_size = 1
t.put("d/x", { "X" })
t.eq(
  "WSL: a file larger than the bin",
  delete({ "d/x" }),
  { asked = 1, left = { "d/x" }, undo = 0 }
)
only("d", { "x" })
bin_size = 1000
drive = nil
t.eq("WSL: nobody knows the drive", delete({ "d/x" }), { asked = 1, left = { "d/x" }, undo = 0 })
t.eq("... no program is started", #scripts, 0)
only("d", { "x" })
drive = "C"

-- ── the count of links is an old one (WSL, network) ───────────────────────────
local fs_lstat = vim.uv.fs_lstat
---`d` on `g/x`, deleted for good by a program that answers `ok`, seen through a cache.
local function through_cache(name, ok, seen_there)
  vim.fn.delete(t.path("g"), "rf")
  t.put("g/lost", { "L" })
  local stat = fs_lstat(t.path("g/lost"))
  claims = ok
  after_program = function()
    after_program = nil
    vim.uv.fs_lstat = function(path)
      local now = fs_lstat(path)
      if path == t.path("g/lost") then return seen_there and stat or now end
      if now and path:find("lost.keep-", 1, true) then now.nlink = 2 end
      return now
    end
  end
  asked, t.said = {}, {}
  trash.delete_current({ paths = { t.path("g/lost") } })
  vim.wait(5000, function()
    return t.heard("to trash") -- the closing line
  end, 5)
  vim.uv.fs_lstat, claims = fs_lstat, true
  local left = t.ls("g")
  t.eq(name .. ": one link is left", #left, 1)
  t.eq("... whole", t.cat("g/" .. left[1]), "L")
  t.eq("... the message names it", t.heard(left[1]), true)
end
for _, where in ipairs({ "wsl", "network" }) do
  system = where == "wsl" and "wsl" or "windows"
  guard.counts_links = function()
    return false
  end
  through_cache(where .. ": the program failed, the count says kept", false, false)
  through_cache(where .. ": the program says ok, the file is seen there", true, true)
  through_cache(where .. ": the program failed, the file is seen there", false, true)
end
vim.fn.delete(t.path("g"), "rf")
t.put("g/x", { "X" })
local refused = guard.settle(guard.hold({ t.path("g/x") }, {}), { { ok = false, err = "in use" } })
t.eq("the program left it alone", refused, { { ok = false, path = t.path("g/x"), err = "in use" } })
only("g", { "x" })
-- a stranger at the old place that reads under the number of the held file: the second link is the last one
do
  local real_lstat, real_unlink = vim.uv.fs_lstat, vim.uv.fs_unlink
  local function stat(size, sec)
    local at = { sec = sec, nsec = 0 }
    return { ino = 2 ^ 60, dev = 1, nlink = 1, size = size, mtime = at, birthtime = at, ctime = at }
  end
  local seen = { ["/p"] = stat(3, 2), ["/p.keep"] = stat(1, 1) }
  local removed = {}
  vim.uv.fs_lstat = function(path)
    return seen[path]
  end
  vim.uv.fs_unlink = function(path)
    removed[#removed + 1] = path
    return true
  end
  local held = { { path = "/p", guard = "/p.keep", nlink = 2, ino = 2 ^ 60, dev = 1, sure = true } }
  local out = guard.settle(held, { { ok = true } })
  t.eq(
    "a stranger under the number: the last link stays",
    { removed, out[1].ok, out[1].path },
    { {}, false, "/p.keep" }
  )
  -- a stranger that agrees in number, size and times (an unpacked archive): it has no second link
  seen["/p"], seen["/p.keep"] = stat(1, 1), stat(1, 1)
  out = guard.settle(held, { { ok = true } })
  t.eq(
    "a twin without a second link: the last link stays",
    { removed, out[1].ok, out[1].path },
    { {}, false, "/p.keep" }
  )
  -- old attributes of the held file (WSL, the network): other times, and a count that still says two
  seen["/p"], seen["/p.keep"] = stat(1, 1), stat(1, 2)
  seen["/p.keep"].nlink, held[1].sure = 2, false
  out = guard.settle(held, { { ok = true } })
  t.eq(
    "old attributes under the number: the last link stays",
    { removed, out[1].ok, out[1].path },
    { {}, false, "/p.keep" }
  )
  vim.uv.fs_lstat, vim.uv.fs_unlink = real_lstat, real_unlink
end
t.put("g/x", { "X" })
t.eq("both say it is in the bin", delete({ "g/x" }), { asked = 0, left = {}, undo = 1 })
t.eq("... with the check for a bin", scripts[1]:find("Get-Bin 'C'", 1, true) ~= nil, true)
platform.wsl_windows_side = real_side

-- ── which drive it is ─────────────────────────────────────────────────────────
local real_path, real_stat = vim.uv.fs_realpath, vim.uv.fs_stat
local lies, devs = {}, {}
vim.uv.fs_realpath = function(path)
  return lies[path]
end
vim.uv.fs_stat = function(path)
  return devs[path] and { dev = devs[path] }
end
devs = { ["C:/"] = 1, ["C:\\p"] = 1, ["C:\\usb"] = 2, ["/mnt/c"] = 1, ["/mnt/c/p"] = 1 }
lies = {
  ["C:/p"] = "C:\\p",
  ["C:/usb"] = "C:\\usb",
  ["Z:/"] = "\\\\server\\share",
  ["/mnt/c/p"] = "/mnt/c/p",
  ["/mnt/c/home"] = "/home/x",
}
system = "windows"
t.eq("a local drive", real_drive_of("C:\\p\\x"), "C")
t.eq("a volume mounted below it", real_drive_of("C:/usb/x"), nil)
t.eq("a network drive with a letter", real_drive_of("Z:/x"), nil)
t.eq("a folder that is not there", real_drive_of("C:/none/x"), nil)
system = "wsl"
t.eq("WSL: a Windows drive", real_drive_of("/mnt/c/p/x"), "C")
t.eq("WSL: a link out of it", real_drive_of("/mnt/c/home/x"), nil)
t.eq("the count of links: not believed in WSL", real_counts("/mnt/c/p/x"), false)
system = "windows"
t.eq("... on a network drive with a letter", real_counts("Z:/x"), false)
t.eq("... on a local one it is", real_counts("C:/p/x"), true)
vim.uv.fs_realpath, vim.uv.fs_stat = real_path, real_stat

-- ── mode = "permanent" ────────────────────────────────────────────────────────
system = "windows"
trash.setup({ enabled = true, confirm = false, mode = "permanent" }, t.adapter)
t.put("e/x", { "" })
asked, scripts = {}, {}
trash.delete_current({ paths = { t.path("e/x") } })
t.eq("permanent: gone, no question, no program", { t.ls("e"), #asked, #scripts }, { {}, 0, 0 })

vim.cmd.cd("/")
t.finish("trash_delete_kept_spec")
