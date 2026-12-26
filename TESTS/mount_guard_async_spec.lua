-- TESTS/mount_guard_async_spec.lua -- the walk of a large tree does not hold the editor, and nothing is deleted or
-- replaced unless it ran to the end over a tree that stayed as it was. Devices are stubbed, nothing is mounted.
--
--   nvim --clean --headless -u NONE -l TESTS/mount_guard_async_spec.lua

---@diagnostic disable: need-check-nil, duplicate-set-field
local uv = vim.uv
local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

require("filetree.refs").setup({ enabled = false })
local xdg = require("filetree.features.fileops.trash.xdg")
local walk = require("filetree.features.fileops.trash.device_walk")
local conflict = require("filetree.util.conflict")
local changed = require("filetree.util.changed")
xdg.MOUNTINFO = t.path("no-such-list")

-- paths that pretend to lie on another device, and a scan that pretends to fail
local elsewhere, broken = {}, nil
local real_lstat, real_scandir, real_next = uv.fs_lstat, uv.fs_scandir, uv.fs_scandir_next
local listed = setmetatable({}, { __mode = "k" })
uv.fs_lstat = function(path, cb)
  assert(not cb)
  local stat, err, code = real_lstat(path)
  if stat and elsewhere[vim.fs.normalize(path)] then stat.dev = stat.dev + 1 end
  return stat, err, code
end
uv.fs_scandir = function(path, cb)
  if broken then broken(path) end
  local scan, err, code = real_scandir(path, cb)
  if scan then listed[scan] = path end
  return scan, err, code
end
uv.fs_scandir_next = function(scan)
  local name, kind = real_next(scan)
  if name and elsewhere[vim.fs.normalize(listed[scan] .. "/" .. name)] then kind = "link" end
  return name, kind
end

local FOLDERS = 12
local was = { walk.SLICE_FOLDERS, walk.SLICE_MS, walk.TIMEOUT_MS }

local function fresh()
  elsewhere, broken = {}, nil
  walk.SLICE_FOLDERS, walk.SLICE_MS, walk.TIMEOUT_MS = 2, was[2], was[3]
  t.said = {}
  vim.fn.delete(t.path("m"), "rf")
  for i = 1, FOLDERS do
    t.put(("m/big/d%02d/data"):format(i), { "KEEP" })
  end
  t.put("m/small/data", { "SMALL" })
  t.put("m/new", { "NEW" })
end

---Every file of the big tree is still there.
local function whole()
  for i = 1, FOLDERS do
    if t.cat(("m/big/d%02d/data"):format(i)) ~= "KEEP" then return false end
  end
  return true
end

---Start the check of `rel`; the returned table has `done` and `why` once it is answered.
local function ask(rel)
  local got = {}
  xdg.mounted_async(t.path(rel), function(why)
    assert(not got.done, "answered twice")
    got.done, got.why = true, why
  end)
  return got
end

local function wait(got)
  vim.wait(5000, function()
    return got.done == true
  end, 1)
  return got
end

local function says(got, what)
  wait(got)
  return got.why ~= nil and got.why:find(what, 1, true) ~= nil
end

-- ── the editor is not held ───────────────────────────────────────────────────
fresh()
local got = ask("m/big")
t.eq("a large tree is not answered at once", got.done, nil)
local turn = {}
vim.defer_fn(function()
  turn.before_answer = not got.done
end, 0)
wait(got)
t.eq("... the editor has its turn meanwhile", turn.before_answer, true)
t.eq("... and a plain tree is free", { got.done, got.why }, { true })
t.eq("... it says what it waits for", t.heard("Checking for mounted volumes"), true)

fresh()
t.eq("a small tree is answered at once", ask("m/small").done, true)

-- ── everything else is a refusal ─────────────────────────────────────────────
fresh()
elsewhere[t.path("m/big/d01")] = true
t.eq("a mounted folder", says(ask("m/big"), "mounted below it"), true)

fresh()
walk.SLICE_FOLDERS, walk.TIMEOUT_MS = 1, 20
broken = function()
  uv.sleep(10)
end
t.eq("the time limit", says(ask("m/big"), "took too long"), true)

fresh()
got = ask("m/big")
xdg.cancel_checks()
t.eq("a check that is called off", { got.done, says(got, "called off") }, { true, true })

fresh()
local calls = 0
broken = function()
  calls = calls + 1
  if calls > 4 then error("boom") end
end
t.eq("a check that fails", says(ask("m/big"), "it cannot be checked"), true)

fresh()
got = ask("m/big")
t.eq("a second check of the same folder", says(ask("m/big"), "being checked already"), true)
t.eq("... the first one goes on", wait(got).why, nil)

fresh()
got = ask("m/big")
changed.emit("create", nil, t.path("m/big/d01/late"))
t.eq("something put into it meanwhile", says(got, "changed while it was checked"), true)

fresh()
got = ask("m/big")
uv.sleep(20)
t.put("m/big/late", { "LATE" })
t.eq("a file added by somebody else", says(got, "it changed while it was checked"), true)

fresh()
got = ask("m/big")
assert(uv.fs_rename(t.path("m/big"), t.path("m/moved")))
vim.fn.mkdir(t.path("m/big"), "p")
wait(got)
t.eq("another folder in its place", got.why ~= nil, true)

-- ── mode = "permanent" ───────────────────────────────────────────────────────
local trash = require("filetree.features.fileops.trash")
trash.setup({ enabled = true, confirm = false, mode = "permanent" }, t.adapter)

local function delete()
  local run = {}
  trash.delete(t.path("m/big"), function(ok)
    run.done, run.ok = true, ok
  end)
  return run
end

fresh()
got = delete()
t.eq("a delete of a large tree does not hold the editor", { got.done, whole() }, { nil, true })
wait(got)
t.eq("... and goes on to delete it", { got.ok, (uv.fs_stat(t.path("m/big"))) }, { true })

fresh()
elsewhere[t.path("m/big/d01")] = true
got = wait(delete())
t.eq("a mount: nothing is deleted", { got.ok, whole() }, { false, true })

fresh()
got = delete()
xdg.cancel_checks()
wait(got)
t.eq("called off: nothing is deleted", { got.ok, whole() }, { false, true })

fresh()
got = delete()
uv.sleep(20)
t.put("m/big/late", { "LATE" })
wait(got)
t.eq(
  "changed meanwhile: nothing is deleted",
  { got.ok, whole(), t.cat("m/big/late") },
  { false, true, "LATE" }
)

-- ── "Overwrite" ──────────────────────────────────────────────────────────────
local function overwrite(targets, meanwhile)
  local run = {}
  conflict.precheck(targets, function(cleared)
    run.ok, run.why = conflict.replace(targets[1], function()
      return uv.fs_copyfile(t.path("m/new"), targets[1])
    end, t.path("m/new"), cleared)
    run.done = true
  end)
  if meanwhile then meanwhile() end
  return wait(run)
end

fresh()
elsewhere[t.path("m/big/d01")] = true
got = overwrite({ t.path("m/big") })
t.eq("Overwrite of a mounted folder is refused", { got.ok, whole() }, { false, true })

-- the first target is looked at already while the second one still is
fresh()
walk.SLICE_FOLDERS = 3
got = overwrite({ t.path("m/small"), t.path("m/big") }, function()
  changed.emit("create", nil, t.path("m/small/late"))
end)
t.eq(
  "a target changed while the next one was checked stays",
  { got.ok, t.cat("m/small/data") },
  { false, "SMALL" }
)

fresh()
got = overwrite({ t.path("m/big") })
t.eq("a checked folder is replaced", { got.ok, t.cat("m/big") }, { true, "NEW" })

walk.SLICE_FOLDERS, walk.SLICE_MS, walk.TIMEOUT_MS = was[1], was[2], was[3]
uv.fs_lstat, uv.fs_scandir, uv.fs_scandir_next = real_lstat, real_scandir, real_next

t.finish("mount_guard_async_spec")
