-- TESTS/device_walk_spec.lua -- the check for another device below a folder, alone and split over threads: whatever
-- is not clearly "nothing found" refuses. Devices and failures are stand-ins, nothing is mounted.
--
--   nvim --clean --headless -u NONE -l TESTS/device_walk_spec.lua

---@diagnostic disable: need-check-nil, duplicate-set-field
local uv = vim.uv
local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

local walk = require("filetree.features.fileops.trash.device_walk")

for i = 1, 9 do
  t.put(("m/d%d/in/data"):format(i), { "X" })
  t.put(("m/d%d/plain/data"):format(i), { "X" })
end
local root = t.path("m")
local dev = assert(uv.fs_stat(root)).dev
local windows = package.config:sub(1, 1) == "\\"

---Walk with `LIMIT` and a thread prelude of their own; returns the reason.
local function walked(limit, prelude, at)
  local was_limit, was_prelude = walk.LIMIT, walk.prelude
  walk.LIMIT, walk.prelude = limit, prelude or ""
  local ran, why = pcall(walk.walk, at or root, dev, windows)
  walk.LIMIT, walk.prelude = was_limit, was_prelude
  assert(ran, why)
  return why
end

local function says(why, what)
  return why ~= nil and why:find(what, 1, true) ~= nil
end

-- every folder called "in" pretends to be a mounted volume (a scan calls one a link)
local MOUNTED = [[
  local fs = ...
  local next_of, lstat = fs.fs_scandir_next, fs.fs_lstat
  fs.fs_scandir_next = function(handle)
    local name, kind = next_of(handle)
    if name == "in" then kind = "link" end
    return name, kind
  end
  fs.fs_lstat = function(path)
    local st, err = lstat(path)
    if st and path:match("/in$") then st.dev = st.dev + 1 end
    return st, err
  end
]]
local UNREADABLE = [[
  local fs = ...
  local scandir = fs.fs_scandir
  fs.fs_scandir = function(path)
    if path:match("/in$") then return nil, "EACCES: permission denied" end
    return scandir(path)
  end
]]
-- the same, told after the names instead of at once
local CUT_LISTING = [[
  local fs = ...
  local next_of = fs.fs_scandir_next
  fs.fs_scandir_next = function(handle)
    local name, kind = next_of(handle)
    if not name then return nil, "EIO: i/o error" end
    return name, kind
  end
]]

-- ── in threads ───────────────────────────────────────────────────────────────
for _, limit in ipairs({ 0, 3 }) do
  local at = " (limit " .. limit .. ")"
  t.eq("threads: a plain tree is free" .. at, walked(limit), nil)
  t.eq("threads: mounted below" .. at, says(walked(limit, MOUNTED), "mounted below it"), true)
  t.eq(
    "threads: a part that cannot be read" .. at,
    says(walked(limit, UNREADABLE), "not all of it can be read (EACCES"),
    true
  )
  t.eq(
    "threads: a listing that breaks off" .. at,
    says(walked(limit, CUT_LISTING), "not all of it can be read (EIO"),
    true
  )
end

t.eq("a thread that fails", says(walked(0, "error('boom')"), "the check failed"), true)
t.eq(
  "a thread that says nothing",
  says(walked(0, "local fs = ... fs.fs_write = function() end"), "did not answer"),
  true
)
t.eq(
  "a thread that says something else",
  says(
    walked(0, "local fs = ... local w = fs.fs_write fs.fs_write = function(fd) w(fd, 'ok\\n') end"),
    "did not answer"
  ),
  true
)
t.eq(
  "a thread cut short without a finding",
  says(
    walked(
      0,
      [[local fs = ... local w = fs.fs_write
        fs.fs_write = function(fd, line) w(fd, (line:gsub(" ok\n", " stopped\n"))) end]]
    ),
    "cut short"
  ),
  true
)

-- a long reason is cut between characters: with one byte in front or without, one of the two cuts falls inside
for _, front in ipairs({ "", "x" }) do
  local why = walked(0, ("error(('%s') .. ('\195\164'):rep(400))"):format(front))
  local high = why:gsub("[%z\1-\127]", "")
  t.eq(
    "a long reason keeps whole characters (" .. #front .. ")",
    { #high > 0, #high % 2 },
    { true, 0 }
  )
end

local new_thread, pipe = uv.new_thread, uv.pipe
uv.new_thread = function()
  return nil, "EAGAIN: no more threads"
end
t.eq("no thread starts", says(walked(0), "it cannot be checked (EAGAIN"), true)
local started = 0
uv.new_thread = function(...)
  started = started + 1
  if started > 1 then error("no more threads") end
  return new_thread(...)
end
t.eq("only one thread starts", says(walked(3), "it cannot be checked"), true)
uv.new_thread = function()
  error("a small tree must not start a thread")
end
t.eq("a small tree takes no thread", walked(walk.LIMIT), nil)
uv.new_thread = new_thread
uv.pipe = function()
  return nil, "EMFILE"
end
t.eq("no pipe", says(walked(0), "it cannot be checked (no pipe)"), true)
uv.pipe = pipe

-- ── what is looked at one by one ─────────────────────────────────────────────
do
  local next_of, lstat = uv.fs_scandir_next, uv.fs_lstat
  local kind_of = {}
  local asked = {}
  uv.fs_scandir_next = function(handle)
    local name, kind = next_of(handle)
    if name and kind_of[name] ~= nil then kind = kind_of[name] or nil end
    return name, kind
  end
  uv.fs_lstat = function(path)
    asked[#asked + 1] = vim.fs.basename(path)
    return lstat(path)
  end
  local function looked(win)
    asked = {}
    walk.walk(t.path("m/d1"), dev, win)
    table.sort(asked)
    return asked
  end
  t.eq("Windows: a plain folder is not looked at", looked(true), {})
  t.eq("elsewhere: every folder is", looked(false), { "in", "plain" })
  -- `false`: a scan that gives no kind
  for label, kind in pairs({ link = "link", unknown = "unknown", ["no kind"] = false }) do
    kind_of = { ["in"] = kind }
    t.eq("Windows: looked at when the scan says " .. label, looked(true), { "in" })
  end
  uv.fs_scandir_next, uv.fs_lstat = next_of, lstat
end

t.finish("device_walk_spec")
