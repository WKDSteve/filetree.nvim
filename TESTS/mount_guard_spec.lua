-- TESTS/mount_guard_spec.lua -- without a list of mounts (macOS, Windows) nothing is deleted or moved that reaches into
-- another device: the devices are stubbed, nothing is mounted for real.
--
--   nvim --clean --headless -u NONE -l TESTS/mount_guard_spec.lua

---@diagnostic disable: need-check-nil, duplicate-set-field
-- argv as the plugin names it, not the full path it starts: that is planted_program_spec.lua's business
package.loaded["filetree.util.start_argv"] = nil
package.preload["filetree.util.start_argv"] = function()
  return function(argv)
    return argv
  end
end

local uv = vim.uv
local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

require("filetree.refs").setup({ enabled = false })
local xdg = require("filetree.features.fileops.trash.xdg")
local conflict = require("filetree.util.conflict")
xdg.MOUNTINFO = t.path("no-such-list")

-- paths that pretend to lie on another device, and folders that pretend not to be readable
local elsewhere, unreadable = {}, {}
local real_lstat, real_stat, real_scandir = uv.fs_lstat, uv.fs_stat, uv.fs_scandir
local real_next = uv.fs_scandir_next
local listed = setmetatable({}, { __mode = "k" }) -- scan -> the folder it lists
local function moved_device(path, stat)
  if stat and elsewhere[vim.fs.normalize(path)] then stat.dev = stat.dev + 1 end
  return stat
end
uv.fs_lstat = function(path, cb)
  assert(not cb)
  local stat, err, code = real_lstat(path)
  return moved_device(path, stat), err, code
end
uv.fs_scandir = function(path, cb)
  local denied = unreadable[vim.fs.normalize(path)]
  if denied then return nil, denied == true and "EACCES: permission denied" or denied end
  local scan, err, code = real_scandir(path, cb)
  if scan then listed[scan] = path end
  return scan, err, code
end
-- a mounted volume is a reparse point on Windows, which a scan calls a link: what pretends to be one is listed so
uv.fs_scandir_next = function(scan)
  local name, kind = real_next(scan)
  if name and elsewhere[vim.fs.normalize(listed[scan] .. "/" .. name)] then kind = "link" end
  return name, kind
end

local function fresh()
  elsewhere, unreadable = {}, {}
  vim.fn.delete(t.path("m"), "rf")
  t.put("m/top/in/data", { "MOUNTED" })
  t.put("m/new", { "NEW" })
end

local function refused(path, says)
  local why = xdg.mounted(path)
  return why ~= nil and why:find(says, 1, true) ~= nil
end

fresh()
t.eq("a plain tree is free", xdg.mounted(t.path("m/top")), nil)
elsewhere[t.path("m/top/in")] = true
t.eq("a folder on another device below it", refused(t.path("m/top"), "mounted below it"), true)
t.eq(
  "the folder itself on another device",
  refused(t.path("m/top/in"), "it is a mount point"),
  true
)

fresh()
unreadable[t.path("m/top/in")] = true
t.eq("a part that cannot be read", refused(t.path("m/top"), "not all of it can be read"), true)
unreadable[t.path("m/top/in")] = "EACCES: two\nlines"
t.eq("... and the reason is one line", refused(t.path("m/top"), "EACCES: two?lines"), true)

-- "Overwrite"
fresh()
elsewhere[t.path("m/top/in")] = true
local wrote = false
local ok, err = conflict.replace(t.path("m/top"), function()
  wrote = true
  return true
end, t.path("m/new"))
t.eq("Overwrite refuses", { ok, wrote, tostring(err):find("mounted below it", 1, true) ~= nil }, {
  false,
  false,
  true,
})
t.eq("... and what is there stays", t.cat("m/top/in/data"), "MOUNTED")

-- mode = "permanent"
fresh()
elsewhere[t.path("m/top/in")] = true
local trash = require("filetree.features.fileops.trash")
trash.setup({ enabled = true, confirm = false, mode = "permanent" }, t.adapter)
t.said = {}
local done
trash.delete(t.path("m/top"), function(success)
  done = success
end)
vim.wait(5000, function()
  return done ~= nil
end)
t.eq("a delete for good refuses", done, false)
t.eq("... and nothing is gone", t.cat("m/top/in/data"), "MOUNTED")

-- macOS: a rename into the trash takes the mounted volume along
fresh()
elsewhere[t.path("m/top/in")] = true
local platform = require("filetree.util.platform")
local was_mac, was_windows = platform.is_mac, platform.is_windows
platform.is_mac = function()
  return true
end
platform.is_windows = function()
  return false
end
vim.env.HOME = t.path("home")
vim.fn.mkdir(t.path("home/.Trash"), "p")
local recycle = require("filetree.features.fileops.trash.recycle")
local possible = recycle.possible
recycle.possible = function()
  return true
end
local answer
recycle.put(t.path("m/top"), function(result)
  answer = result
end)
recycle.possible, platform.is_mac, platform.is_windows = possible, was_mac, was_windows
t.eq("the macOS trash refuses", { answer.ok, t.cat("m/top/in/data") }, { false, "MOUNTED" })

-- `gio` and `trash-put` get nothing that has something mounted in it
fresh()
elsewhere[t.path("m/top/in")] = true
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
}, { __index = platform })
local real_executable, real_system = vim.fn.executable, vim.system
vim.fn.executable = function(name)
  return name == "gio" and 1 or real_executable(name)
end
local ran = {}
vim.system = function(argv, _, on_exit)
  ran[#ran + 1] = table.concat(argv, " ")
  on_exit({ code = 0, signal = 0 })
end
package.loaded["filetree.features.fileops.trash.platform"] = nil
local backend = require("filetree.features.fileops.trash.platform")

local function settled(start)
  local got
  start(function(r)
    got = r
  end)
  vim.wait(5000, function()
    return got ~= nil
  end)
  return got
end

local one = settled(function(cb)
  backend.send(t.path("m/top"), cb)
end)
t.eq("one item: refused, gio not run", { one.ok, #ran }, { false, 0 })

local both = settled(function(cb)
  backend.send_batch({ t.path("m/top"), t.path("m/new") }, cb)
end)
t.eq("a batch: the one with the mount is refused", both[1].ok, false)
t.eq("... and only the other goes to gio", ran, { "gio trash " .. t.path("m/new") })

vim.fn.executable, vim.system = real_executable, real_system

-- links are removed themselves, never walked into
fresh()
t.put("m/target/keep", { "KEEP" })
assert(uv.fs_symlink(t.path("m/target"), t.path("m/top/link"), { junction = true }))
elsewhere[t.path("m/target")] = true
t.eq("a link to another device does not count", xdg.mounted(t.path("m/top")), nil)
t.eq(
  "... and a delete leaves its target",
  { conflict.remove_existing(t.path("m/top")), t.cat("m/target/keep") },
  {
    true,
    "KEEP",
  }
)

uv.fs_lstat, uv.fs_stat, uv.fs_scandir = real_lstat, real_stat, real_scandir
uv.fs_scandir_next = real_next

-- a source that cannot be removed: the copy is taken back, so the message must not say "copied"
fresh()
local mutate = require("filetree.util.mutate")
local took, why = conflict.replace(t.path("m/top/in/data"), function()
  vim.fn.writefile({ "NEW" }, t.path("m/top/in/data"))
  return false, mutate.SOURCE_STAYS .. t.path("m/new")
end, t.path("m/new"))
t.eq(
  "nothing was moved",
  { took, t.cat("m/top/in/data"), t.cat("m/new") },
  { false, "MOUNTED", "NEW" }
)
t.eq("... and the message says so", {
  tostring(why):find("nothing was moved", 1, true) ~= nil,
  tostring(why):find("copied", 1, true) ~= nil,
}, { true, false })

t.finish("mount_guard_spec")
