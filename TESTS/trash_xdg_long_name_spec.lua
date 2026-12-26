-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, duplicate-set-field
-- TESTS/trash_xdg_long_name_spec.lua -- a name that leaves no room for ".trashinfo" beside it still goes to the
-- XDG trash: shortened there, never inside a UTF-8 character, each under a name of its own, and back under the
-- whole name. `HOME` and `XDG_DATA_HOME` are folders of the spec.
--
--   nvim --clean --headless -u NONE -l TESTS/trash_xdg_long_name_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

if vim.fn.has("linux") ~= 1 then
  print("n/a  the XDG trash of the plugin is used on Linux")
  t.finish("trash_xdg_long_name_spec")
  return
end

vim.env.HOME = t.path("home")
vim.env.XDG_DATA_HOME = t.path("data")
local real_executable = vim.fn.executable
vim.fn.executable = function(name)
  if name == "gio" then return 0 end
  return real_executable(name)
end

local uv = vim.uv
local undo = require("filetree.features.fileops.trash.undo")
local xdg = require("filetree.features.fileops.trash.xdg")
local trash = t.path("data") .. "/Trash"

local function write(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local fd = assert(uv.fs_open(path, "w", 420))
  assert(uv.fs_write(fd, text, 0))
  assert(uv.fs_close(fd))
end
local function read(path)
  local fd = uv.fs_open(path, "r", 420)
  if not fd then return nil end
  local text = uv.fs_read(fd, 100, 0)
  uv.fs_close(fd)
  return text
end
local function count(sub)
  local n = 0
  for _ in vim.fs.dir(trash .. "/" .. sub) do
    n = n + 1
  end
  return n
end

---Send `path` to the trash as the plugin does; the name it has there, or false and why.
local function send(path)
  local before = undo.before(path)
  local had = {}
  for name in vim.fs.dir(trash .. "/files") do
    had[name] = true
  end
  local ok, why = xdg.put(path)
  if not ok then return false, why end
  undo.record(path, before)
  for name in vim.fs.dir(trash .. "/files") do
    if not had[name] then return name end
  end
end
local function back()
  local ok
  undo.restore_last(function(o)
    ok = o
  end)
  vim.wait(5000, function()
    return not undo.busy()
  end, 5)
  return ok
end

local dir = t.path("n")
-- { what, name, the length of the name in the trash }
local cases = {
  { "245 bytes, the last that fits as it is", ("n"):rep(245), 245 },
  { "246 bytes", ("n"):rep(246), 245 },
  { "255 bytes", ("m"):rep(255), 245 },
  { "two-byte characters", ("é"):rep(127), 244 },
  { "four-byte characters", "a" .. ("\240\159\142\181"):rep(63), 245 },
  { "bytes that are no UTF-8", ("\128"):rep(250), 245 },
}
for _, case in ipairs(cases) do
  local path = dir .. "/" .. case[2]
  write(path, case[1])
  local stem, why = send(path)
  t.eq(case[1] .. ": goes", { stem and #stem, why }, { case[3] })
  t.eq("... U brings it back under its whole name", { back(), read(path) }, { true, case[1] })
end

-- names that are the same once cut: a number tells them apart, and it fits too
local one, two = dir .. "/" .. ("s"):rep(250) .. "1", dir .. "/" .. ("s"):rep(250) .. "2"
write(one, "one")
write(two, "two")
local first, second = send(one), send(two)
t.eq(
  "two that are alike once cut: both go",
  { first ~= second, #first, #second },
  { true, 245, 245 }
)
t.eq("... the second is numbered", second:sub(-2), ".2")
t.eq("... each comes back as it was", { back(), back(), read(one), read(two) }, {
  true,
  true,
  "one",
  "two",
})

-- a folder
local folder = dir .. "/" .. ("d"):rep(250)
write(folder .. "/in", "inside")
t.eq("a folder of a long name goes", type(send(folder)), "string")
t.eq("... and comes back", { back(), read(folder .. "/in") }, { true, "inside" })

-- a file system that takes less than 255 bytes (eCryptfs: 143)
local real_open = uv.fs_open
local function names_up_to(n)
  uv.fs_open = function(path, ...)
    if path:sub(-10) == ".trashinfo" and #vim.fs.basename(path) > n then
      return nil, "ENAMETOOLONG: name too long: " .. path, "ENAMETOOLONG"
    end
    return real_open(path, ...)
  end
end
local path = dir .. "/" .. ("e"):rep(200)
write(path, "short names only")
names_up_to(143)
local stem = send(path)
uv.fs_open = real_open
t.eq("a trash with shorter names: cut further", stem and #stem + 10 <= 143, true)
t.eq("... and back", { back(), read(path) }, { true, "short names only" })

-- and one where nothing fits: said, and the item stays
names_up_to(0)
local sent, why = send(path)
uv.fs_open = real_open
t.eq("no name fits: refused", sent, false)
t.eq("... said", why:find("takes no name this long", 1, true) ~= nil, true)
t.eq("... the item stays, no record is left", { read(path), count("info") }, {
  "short names only",
  0,
})

t.finish("trash_xdg_long_name_spec")
