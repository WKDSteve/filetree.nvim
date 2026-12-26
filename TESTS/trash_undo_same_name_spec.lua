-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/trash_undo_same_name_spec.lua -- `U` brings back the file that was deleted, never another one of the same
-- name: the trash of a system holds items of every folder, so a name says nothing.
--
-- Windows: the real script in a real PowerShell, against a stand-in of the Recycle Bin (a folder of "$R…"/"$I…"
-- pairs; the shell object is a function of the test). The user's own bin is not opened.
-- Linux and WSL's Linux side: the records of the XDG trash, and what the trash without a tool leaves there.
-- macOS: the inode noted before the delete. The trash folders are temporary and the `mv` of `U` on macOS is done in-process.
--
--   nvim --clean --headless -u NONE -l TESTS/trash_undo_same_name_spec.lua

local this = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(this, ":p:h:h")
vim.opt.rtp:prepend(root)
for _, dep in ipairs({ { "LIB_NVIM_DIR", "lib.nvim", "lib" }, { "UI_NVIM_DIR", "ui.nvim", "ui" } }) do
  for _, dir in ipairs({
    vim.env[dep[1]] or "",
    vim.fn.fnamemodify(root, ":h") .. "/" .. dep[2],
    vim.fn.stdpath("data") .. "/lazy/" .. dep[2],
  }) do
    if dir ~= "" and vim.fn.isdirectory(dir .. "/lua/" .. dep[3]) == 1 then
      vim.opt.rtp:prepend(vim.fs.normalize(dir))
      break
    end
  end
end

local uv = vim.uv
local passed, failed = 0, 0
local function eq(name, got, want)
  if vim.deep_equal(got, want) then
    passed = passed + 1
    print("  ok   " .. name)
  else
    failed = failed + 1
    print(("  FAIL %s  -- got %s, want %s"):format(name, vim.inspect(got), vim.inspect(want)))
  end
end

vim.notify = function() end
local work = vim.fs.normalize(vim.fn.tempname()) .. "_same_name"
vim.env.XDG_DATA_HOME = work .. "/data"
vim.fn.mkdir(work, "p")

local function write(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local fd = assert(io.open(path, "wb"))
  fd:write(text)
  fd:close()
end
local function read(path)
  local fd = io.open(path, "rb")
  if not fd then return nil end
  local text = fd:read("*a")
  fd:close()
  return text
end

local undo = require("filetree.features.fileops.trash.undo")
local trash = require("filetree.features.fileops.trash.platform")

---@return boolean ok
---@return string? err
local function restore(entry)
  local done, got_ok, got_err = false, nil, nil
  undo.restore(entry, function(o, e)
    done, got_ok, got_err = true, o, e
  end)
  assert(
    vim.wait(60000, function()
      return done
    end, 20),
    "the restore never answered"
  )
  return got_ok, got_err
end

-- ── Windows ──────────────────────────────────────────────────────────────────

local function u16(text)
  return vim.iconv(text, "utf-8", "utf-16le")
end
local function int(n, bytes)
  local out = {}
  for i = 1, bytes do
    out[i] = string.char(n % 256)
    n = math.floor(n / 256)
  end
  return table.concat(out)
end
-- FILETIME of an epoch second: too many digits for a double, so in two halves
local function filetime(epoch)
  local seconds = epoch + 11644473600
  local low = (seconds % 2 ^ 32) * 10000000
  local high = math.floor(seconds / 2 ^ 32) * 10000000
  return int(low % 2 ^ 32, 4) .. int(high + math.floor(low / 2 ^ 32), 4)
end

local bin = work .. "/bin"
local shown = {}
---Put an item into the stand-in of the bin.
---@param id string
---@param from string   The full path it came from.
---@param epoch integer
---@param opts? { name?: string, version?: integer, record?: boolean, folder?: boolean }
local function in_bin(id, from, epoch, opts)
  opts = opts or {}
  local win = (from:gsub("/", "\\"))
  local ext = from:match("%.[^./\\]+$") or ""
  local r = bin .. "/$R" .. id .. ext
  if opts.folder then
    write(r .. "/inner.txt", "from " .. from .. " at " .. epoch)
  else
    write(r, "from " .. from .. " at " .. epoch)
  end
  if opts.record ~= false then
    local path = u16(win .. "\0")
    local head = int(opts.version or 2, 8) .. int(1, 8) .. filetime(epoch)
    if opts.version == 1 then
      path = path .. ("\0"):rep(520 - #path)
    else
      head = head .. int(#path / 2, 4)
    end
    write(bin .. "/$I" .. id .. ext, head .. path)
  end
  shown[#shown + 1] = {
    Path = (r:gsub("/", "\\")),
    Name = opts.name or vim.fn.fnamemodify(from, ":t"),
    Folder = (vim.fs.dirname(from):gsub("/", "\\")),
  }
end
local function empty_bin()
  vim.fn.delete(bin, "rf")
  shown = {}
end

-- The shell as the script sees it: Name and DeletedFrom are what the real one says (DeletedFrom is the folder only).
local function prelude()
  local escape = require("lib.nvim.cross.powershell").escape_single
  local items = {}
  for _, it in ipairs(shown) do
    -- as the real bin: an item that was moved out is not listed, although its record stays behind
    if uv.fs_lstat(it.Path) then
      items[#items + 1] = ("(Item '%s' '%s' '%s')"):format(
        escape(it.Path),
        escape(it.Name),
        escape(it.Folder)
      )
    end
  end
  return [[function Item($p, $n, $f) { $o = [pscustomobject]@{ Path = $p; Name = $n; Folder = $f };
      $o | Add-Member ScriptMethod ExtendedProperty { param($k) if ($k -eq 'System.Recycle.DeletedFrom') { $this.Folder } };
      $o | Add-Member ScriptMethod Verbs { @() }; $o };
    $script:all = @(]] .. table.concat(items, ",") .. [[);
    function New-Object { $s = [pscustomobject]@{};
      $s | Add-Member ScriptMethod Namespace { $b = [pscustomobject]@{}; $b | Add-Member ScriptMethod Items { $script:all }; $b }; $s };
    ]]
end

if vim.fn.has("win32") == 1 and vim.fn.executable("powershell") == 1 then
  local real_run = undo._run
  undo._run = function(argv, cb)
    argv[#argv] = prelude() .. argv[#argv]
    real_run(argv, cb)
  end
  local now = os.time()
  local a, b = work .. "/a/notes.txt", work .. "/b/notes.txt"
  vim.fn.mkdir(work .. "/a", "p")
  vim.fn.mkdir(work .. "/b", "p")
  local function entry(path, since, till)
    return {
      platform = "windows",
      name = vim.fn.fnamemodify(path, ":t"),
      original_path = path,
      since = since,
      till = till,
    }
  end

  -- the other folder's file is first in the bin, and the younger one
  in_bin("OTHER1", b, now)
  in_bin("MINE01", a, now - 5)
  local ok, err = restore(entry(a, now - 6, now - 4))
  eq("windows: restored", { ok, err }, { true, nil })
  eq("windows: it is the file of that folder", read(a), "from " .. a .. " at " .. (now - 5))
  eq("windows: the other one stays in the bin", read(bin .. "/$ROTHER1.txt") ~= nil, true)
  vim.fn.delete(a)

  -- only a file of that name from another folder is left: nothing is moved
  ok, err = restore(entry(a, now - 6, now - 4))
  eq("windows: no match, not restored", ok, false)
  eq("windows: ... and said", err:find("not found", 1, true) ~= nil, true)
  eq("windows: ... nothing at the old place", read(a), nil)
  eq("windows: ... nothing taken from the bin", read(bin .. "/$ROTHER1.txt") ~= nil, true)

  -- several from the same place: the last one of this delete, not the first in the list, nor one deleted later
  empty_bin()
  in_bin("OLDEST", a, now - 500)
  in_bin("MINE02", a, now - 100)
  in_bin("LATER1", a, now)
  ok = restore(entry(a, now - 101, now - 99))
  eq(
    "windows: of three, the one of that time",
    { ok, read(a) },
    { true, "from " .. a .. " at " .. (now - 100) }
  )
  vim.fn.delete(a)
  ok = restore(entry(a))
  eq(
    "windows: without a time, the last one",
    { ok, read(a) },
    { true, "from " .. a .. " at " .. now }
  )
  vim.fn.delete(a)
  ok = restore(entry(a, now - 50, now - 40))
  eq("windows: none of that time, nothing restored", { ok, read(a) }, { false, nil })

  -- Explorer hides extensions: the Name lacks it, and `notes.txt` may be shown for `notes.txt.txt`
  empty_bin()
  in_bin("DOUBLE", a .. ".txt", now, { name = "notes.txt" })
  in_bin("HIDDEN", a, now, { name = "notes" })
  ok = restore(entry(a, now - 1, now))
  eq("windows: hidden extensions", { ok, read(a) }, { true, "from " .. a .. " at " .. now })
  vim.fn.delete(a)

  -- what was noted of the item before the delete tells it from an older one of the same path
  empty_bin()
  in_bin("OLDER", a, now)
  local older = bin .. "/$ROLDER.txt"
  local of_it = undo.before(older)
  local mine = entry(a, now - 1, now)
  mine.kind, mine.size, mine.mtime = "file", of_it.size + 1, of_it.mtime
  local err_other
  ok, err_other = restore(mine)
  eq("windows: another size, another version: left", { ok, read(a) }, { false, nil })
  eq("windows: ... and said", tostring(err_other):find("another version", 1, true) ~= nil, true)
  mine.size = of_it.size
  mine.mtime = { sec = of_it.mtime.sec - 60, nsec = of_it.mtime.nsec }
  eq("windows: another time of writing: left", { (restore(mine)), read(a) }, { false, nil })
  mine.mtime = of_it.mtime
  ok = restore(mine)
  eq(
    "windows: size and time as noted: restored",
    { ok, read(a) },
    { true, "from " .. a .. " at " .. now }
  )
  vim.fn.delete(a)

  -- a folder has no size to compare: its time of writing alone
  empty_bin()
  local grp = work .. "/a/grp"
  in_bin("FOLDER", grp, now, { folder = true })
  local of_folder = undo.before(bin .. "/$RFOLDER")
  local folder = entry(grp, now - 1, now)
  folder.kind, folder.size = of_folder.kind, of_folder.size
  folder.mtime = { sec = of_folder.mtime.sec - 60, nsec = of_folder.mtime.nsec }
  eq(
    "windows: a folder of another time: left",
    { (restore(folder)), uv.fs_lstat(grp) == nil },
    { false, true }
  )
  folder.mtime = of_folder.mtime
  ok = restore(folder)
  eq(
    "windows: a folder as noted: restored",
    { ok, read(grp .. "/inner.txt") },
    { true, "from " .. grp .. " at " .. now }
  )
  vim.fn.delete(grp, "rf")

  -- an apostrophe and square brackets, with what was noted
  empty_bin()
  local marks = work .. "/a/it's [1] note.txt"
  in_bin("MARKS1", marks, now)
  local of_marks = undo.before(bin .. "/$RMARKS1.txt")
  local marked = entry(marks, now - 1, now)
  marked.kind, marked.size, marked.mtime = "file", of_marks.size + 1, of_marks.mtime
  eq(
    "windows: apostrophe and brackets, another size: left",
    { (restore(marked)), read(marks) },
    { false, nil }
  )
  marked.size = of_marks.size
  ok = restore(marked)
  eq(
    "windows: apostrophe and brackets: restored",
    { ok, read(marks) },
    { true, "from " .. marks .. " at " .. now }
  )
  vim.fn.delete(marks)

  -- an item without a record cannot be told: not taken for ours. The older form of the record is read.
  empty_bin()
  in_bin("NOINFO", a, now, { record = false })
  ok = restore(entry(a, now - 1, now))
  eq("windows: an item without a record is left alone", { ok, read(a) }, { false, nil })
  in_bin("VISTA1", a, now, { version = 1 })
  ok = restore(entry(a, now - 1, now))
  eq("windows: a record of version 1", { ok, read(a) }, { true, "from " .. a .. " at " .. now })
  vim.fn.delete(a)

  -- a quote and a letter beyond ASCII
  empty_bin()
  local odd = work .. "/a/it's Überblick.txt"
  in_bin("QUOTED", odd, now)
  ok = restore(entry(odd, now - 1, now))
  eq("windows: quote and umlaut in the path", { ok, read(odd) ~= nil }, { true, true })
  undo._run = real_run
else
  print("  n/a  windows: no PowerShell of Windows here")
end

-- ── Linux ────────────────────────────────────────────────────────────────────

-- No tool of the trash here.
local real_executable = vim.fn.executable
vim.fn.executable = function(name)
  if name == "gio" or name == "trash-put" or name == "trash" then return 0 end
  return real_executable(name)
end

local function send(paths)
  local results
  trash._xdg_batch(paths, function(r)
    results = r
  end)
  assert(vim.wait(5000, function()
    return results ~= nil
  end, 5))
  return results
end
local noted = {}
local function linux(path, since, till)
  local before = noted[path] or {}
  return {
    dev = before.dev,
    ino = before.ino,
    kind = before.kind,
    size = before.size,
    mtime = before.mtime,
    platform = "linux",
    name = vim.fs.basename(path),
    original_path = path,
    since = since,
    till = till,
  }
end

do
  local a, b = work .. "/la/no te%.txt", work .. "/lb/no te%.txt"
  write(a, "A")
  write(b, "B")
  noted[a], noted[b] = undo.before(a), undo.before(b)
  local res = send({ a, b })
  eq("xdg: both went", { res[1].ok, res[2].ok, read(a), read(b) }, { true, true, nil, nil })
  eq("xdg: the second did not overwrite the first", #vim.fn.readdir(work .. "/data/Trash/files"), 2)
  local ok = restore(linux(b))
  eq("linux: the file of that folder", { ok, read(b), read(a) }, { true, "B", nil })
  ok = restore(linux(b))
  eq("linux: something stands at the old place: refused", ok, false)
  vim.fn.delete(b)
  local err
  ok, err = restore(linux(b))
  eq("linux: only the other folder's is left: not restored", { ok, read(b) }, { false, nil })
  eq("linux: ... and said", err:find("Nothing was moved", 1, true) ~= nil, true)
  ok = restore(linux(a))
  eq("linux: the other one comes back to its own place", { ok, read(a) }, { true, "A" })
  eq("linux: no record stays", #vim.fn.readdir(work .. "/data/Trash/info"), 0)

  -- the record is written before the move and goes when that fails
  local gone = work .. "/la/never there.txt"
  local before = #vim.fn.readdir(work .. "/data/Trash/info")
  local real = uv.fs_rename
  uv.fs_rename = function()
    return nil, "EBUSY: resource busy", "EBUSY"
  end
  write(gone, "stays")
  res = send({ gone })
  uv.fs_rename = real
  eq("xdg: a failed move is said", { res[1].ok, read(gone) }, { false, "stays" })
  eq("xdg: ... and leaves no record", #vim.fn.readdir(work .. "/data/Trash/info"), before)
end

-- ── macOS ────────────────────────────────────────────────────────────────────

do
  local real_has, home = vim.fn.has, vim.env.HOME
  vim.fn.has = function(what)
    if what == "mac" then return 1 end
    return real_has(what)
  end
  vim.env.HOME = work .. "/home"
  local bin_mac = work .. "/home/.Trash"
  vim.fn.mkdir(bin_mac, "p")
  local a = work .. "/ma/todo.txt"
  write(a, "A")
  local before = undo.before(a)
  -- somebody else's file has the name in the trash; Finder gave ours another one
  write(bin_mac .. "/todo.txt", "other")
  assert(uv.fs_rename(a, bin_mac .. "/todo 12.34.56.txt"))
  local entry = { platform = "mac", name = "todo.txt", original_path = a }
  local ok = restore(entry)
  eq("mac: unknown which file it was: nothing is moved", { ok, read(a) }, { false, nil })
  entry.dev, entry.ino = before.dev, 2 ^ 60
  entry.size, entry.mtime = before.size, before.mtime
  -- both read under one number above 2^53, as neighbours on NTFS do: size and times tell them apart
  local real_lstat = uv.fs_lstat
  uv.fs_lstat = function(path, ...)
    local s = real_lstat(path, ...)
    if s and path:find(bin_mac, 1, true) then s.ino = 2 ^ 60 end
    return s
  end
  ok = restore(entry)
  uv.fs_lstat = real_lstat
  eq("mac: the deleted file, under its new name in the trash", { ok, read(a) }, { true, "A" })
  eq("mac: the other one stays", read(bin_mac .. "/todo.txt"), "other")
  vim.fn.has, vim.env.HOME = real_has, home
end

vim.fn.delete(work, "rf")
print(("\nfiletree.nvim trash_undo_same_name_spec: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
  vim.cmd("cq")
else
  vim.cmd("qa!")
end
