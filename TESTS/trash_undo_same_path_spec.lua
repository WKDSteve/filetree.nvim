-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/trash_undo_same_path_spec.lua -- the same path deleted twice within a moment, and the newer item gone from
-- the trash: `U` must not bring the older one back as if it were the newer. The trash is a temporary XDG_DATA_HOME, no
-- program of a trash is run.
--
--   nvim --clean --headless -u NONE -l TESTS/trash_undo_same_path_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

local uv = vim.uv
vim.env.XDG_DATA_HOME = t.path("data")
vim.fn.mkdir(t.path("data/Trash/files"), "p")
vim.fn.mkdir(t.path("data/Trash/info"), "p")

local gio = false
local real_executable = vim.fn.executable
vim.fn.executable = function(name)
  if name == "gio" then return gio and 1 or 0 end
  if name == "trash-put" or name == "trash" then return 0 end
  return real_executable(name)
end

local undo = require("filetree.features.fileops.trash.undo")
local platform = require("filetree.features.fileops.trash.platform")
local xdg = require("filetree.features.fileops.trash.xdg")

-- the programs of a restore are not run: what would have been started is noted
local ran = {}
undo._run = function(argv, cb)
  ran[#ran + 1] = argv
  cb(false, "not run", 1)
end

local function restore(entry)
  local done, ok, err = false, nil, nil
  undo.restore(entry, function(o, e)
    done, ok, err = true, o, e
  end)
  assert(
    vim.wait(5000, function()
      return done
    end, 5),
    "the restore never answered"
  )
  return ok, err
end

---Put `text` at `rel` and delete it with the trash of this plugin, recorded as `d` records it.
---@return TrashEntry entry
---@return string item  The file in the trash.
local function delete(rel, text, system)
  t.put(rel, { text })
  local path = t.path(rel)
  local before = undo.before(path)
  local held = {}
  for name in require("filetree.util.path").entries(t.path("data/Trash/files")) do
    held[name] = true
  end
  local results
  platform._xdg_batch({ path }, function(r)
    results = r
  end)
  assert(vim.wait(5000, function()
    return results ~= nil
  end, 5))
  assert(results[1].ok, results[1].err)
  undo.record(path, before)
  local entry = undo.last()
  entry.platform = system or "linux"
  for name in require("filetree.util.path").entries(t.path("data/Trash/files")) do
    if not held[name] then return entry, t.path("data/Trash/files/" .. name) end
  end
  error("nothing arrived in the trash")
end

---The item and its record are gone from the trash, as after "delete for good" in a file manager.
local function purge(item)
  assert(uv.fs_unlink(item))
  assert(uv.fs_unlink(t.path("data/Trash/info/" .. vim.fs.basename(item) .. ".trashinfo")))
end

local function read(file)
  local ok, lines = pcall(vim.fn.readfile, file)
  return ok and table.concat(lines, "|") or nil
end

-- ── once, and twice with both there: as before ───────────────────────────────
do
  local entry = delete("once/note.txt", "ONCE")
  t.eq("deleted once: restored", { restore(entry), t.cat("once/note.txt") }, { true, "ONCE" })

  local older = delete("both/note.txt", "OLD")
  local newer = delete("both/note.txt", "NEW")
  t.eq("twice: the newer one first", { restore(newer), t.cat("both/note.txt") }, { true, "NEW" })
  vim.fn.delete(t.path("both/note.txt"))
  t.eq("twice: then the older one", { restore(older), t.cat("both/note.txt") }, { true, "OLD" })
end

-- ── the newer one is gone ────────────────────────────────────────────────────
for _, case in ipairs({
  { system = "linux", name = "the trash without a tool" },
  { system = "linux", name = "gio and trash-put (their records)", gio = true },
  { system = "mac", name = "macOS" },
}) do
  local dir = "gone-" .. case.name:gsub("%W", "")
  local _, old_item = delete(dir .. "/note.txt", "OLD", case.system)
  local newer, new_item = delete(dir .. "/note.txt", "NEW", case.system)
  purge(new_item)
  gio, ran = case.gio == true, {}
  local real_has, home = vim.fn.has, vim.env.HOME
  if case.system == "mac" then
    vim.fn.has = function(what)
      if what == "mac" then return 1 end
      return real_has(what)
    end
    vim.env.HOME = t.path("home")
  end
  local ok, err = restore(newer)
  vim.fn.has, vim.env.HOME = real_has, home
  t.eq(
    case.name .. ": the older one is not brought back",
    { ok, t.cat(dir .. "/note.txt") },
    { false, nil }
  )
  t.eq(
    case.name .. ": ... why is said",
    tostring(err):find("another version", 1, true) ~= nil,
    true
  )
  t.eq(case.name .. ": ... it stays in the trash", read(old_item), "OLD")
  t.eq(case.name .. ": ... with its record", xdg.find({ t.path(dir .. "/note.txt") }) ~= nil, true)
  t.eq(case.name .. ": ... no program was started", #ran, 0)
  gio = false
end

-- ── `U` ──────────────────────────────────────────────────────────────────────
do
  local _, old_item = delete("press/note.txt", "OLD")
  local _, new_item = delete("press/note.txt", "NEW")
  purge(new_item)
  t.said = {}
  local got
  undo.restore_last(function(ok)
    got = ok
  end)
  vim.wait(5000, function()
    return not undo.busy()
  end, 5)
  t.eq("U: not restored", { got, t.cat("press/note.txt"), read(old_item) }, { false, nil, "OLD" })
  t.eq("U: nothing is called restored", t.heard("Restored:"), false)
end

-- ── copied to another file system: size and time of the last write ───────────
do
  local entry, item = delete("copy/note.txt", "NEW")
  -- what a copy to another device would be: another device, so the inode says nothing
  entry.dev = entry.dev + 1
  local written = entry.mtime.sec
  assert(uv.fs_utime(item, written - 60, written - 60))
  t.eq("copied: another time of writing is refused", (restore(entry)), false)
  assert(uv.fs_utime(item, written, written))
  local size = entry.size
  entry.size = size + 1
  t.eq("copied: another size is refused", (restore(entry)), false)
  entry.size = size
  t.eq(
    "copied: the same size and time come back",
    { restore(entry), t.cat("copy/note.txt") },
    { true, "NEW" }
  )

  -- a file system without file numbers: size and time of the last write decide, on the same device too
  local numberless = delete("numberless/note.txt", "NONE")
  local real_lstat = uv.fs_lstat
  uv.fs_lstat = function(path, ...)
    local s = real_lstat(path, ...)
    if s and path:find("/Trash/files/", 1, true) then s.ino = 0 end
    return s
  end
  numberless.ino = 0
  t.eq(
    "no file numbers: restored by size and time",
    { restore(numberless), t.cat("numberless/note.txt") },
    { true, "NONE" }
  )
  uv.fs_lstat = real_lstat

  local bare, kept = delete("bare/note.txt", "BARE")
  bare.ino, bare.kind = nil, nil
  t.eq("nothing noted of the item: refused", { (restore(bare)), read(kept) }, { false, "BARE" })
end

-- ── the Recycle Bin: what the script is told ─────────────────────────────────
do
  local script
  local exit = 4
  undo._run = function(argv, cb)
    script = argv[#argv]
    cb(false, "", exit)
  end
  local entry = {
    platform = "windows",
    name = "note.txt",
    original_path = "C:/nowhere/note.txt",
    since = os.time(),
    till = os.time(),
    kind = "file",
    size = 5,
    mtime = { sec = 1000000000, nsec = 123456700 },
  }
  local ok, err = restore(entry)
  t.eq(
    "windows: size and time of the last write go along",
    script:find("$size = [long]5; $written = [long]126444736001234567; ", 1, true) ~= nil,
    true
  )
  t.eq(
    "windows: only other versions in the bin is said",
    { ok, tostring(err):find("another version", 1, true) ~= nil },
    { false, true }
  )
  entry.kind = "directory"
  restore(entry)
  t.eq(
    "windows: a folder has no size to compare",
    script:find("$size = [long]-1; ", 1, true) ~= nil,
    true
  )

  -- WSL has no window of time: without what was noted any older delete would do
  entry.platform, entry.original_path, entry.mtime = "wsl", "/mnt/c/nowhere/note.txt", nil
  script = nil
  ok = restore(entry)
  t.eq("wsl: nothing noted, the bin is not asked", { ok, script }, { false, nil })
  entry.mtime = { sec = 1000000000, nsec = 0 }
  restore(entry)
  t.eq(
    "wsl: noted, it is asked with it",
    script:find("$written = [long]126444736000000000; ", 1, true) ~= nil,
    true
  )
end

t.finish("trash_undo_same_path_spec")
