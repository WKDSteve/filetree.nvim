-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/trash_undo_taken_spec.lua -- `U` when something lies at the old place of the deleted item again:
-- it asks whether to replace that. Without a yes nothing is touched and the undo entry stays; with one,
-- what lies there is set aside, the item restored, and only then the other one goes to the trash, with an
-- undo entry of its own, or stays beside it. Only `mode = "permanent"` deletes it. The trash is a temporary XDG_DATA_HOME and the restore is
-- one rename, so this runs on any system.
--
--   nvim --clean --headless -u NONE -l TESTS/trash_undo_taken_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

vim.env.XDG_DATA_HOME = t.path("data")
vim.fn.mkdir(t.path("data/Trash/files"), "p")
vim.fn.mkdir(t.path("data/Trash/info"), "p")

local real_executable = vim.fn.executable
vim.fn.executable = function(name)
  if name == "gio" then return 0 end
  return real_executable(name)
end
local mv_fails, after_mv = false, nil
local xdg = require("filetree.features.fileops.trash.xdg")
-- the trash is never the system's: what is sent goes into the temporary one, as `send_how` says
local platform = require("filetree.features.fileops.trash.platform")
local send_how, sent = "takes", {}
platform.send = function(path, cb)
  sent[#sent + 1] = path
  if send_how == "raises" then error("no program") end
  if send_how == "deletes for good" then
    assert(vim.uv.fs_unlink(path))
  elseif send_how ~= "refuses" then
    assert(vim.uv.fs_rename(path, assert(xdg.reserve(path)).file))
  end
  local ok = send_how == "takes" or send_how == "deletes for good"
  vim.schedule(function()
    cb({ ok = ok, err = not ok and "trash: no" or nil })
  end)
end
-- which system it is: the trash of the XDG specification, unless a case says otherwise
local system = "linux"
local os_is = require("filetree.util.platform")
for _, name in ipairs({ "windows", "mac", "wsl" }) do
  os_is["is_" .. name] = function()
    return system == name
  end
end
local mode
require("filetree.config").get = function()
  return { features = { trash = { mode = mode } } }
end
-- the rename of the restore, out of the trash: `mv_fails` and `after_mv` say what happens there
local os_rename = vim.uv.fs_rename
vim.uv.fs_rename = function(from, to, ...)
  if not from:find("/data/Trash/files/", 1, true) then return os_rename(from, to, ...) end
  local ok, err, code = nil, "mv: no", "EACCES"
  if not mv_fails then
    ok, err, code = os_rename(from, to, ...)
  end
  if after_mv then after_mv() end
  return ok, err, code
end
-- the shared dialog, answered with `yes`
local asked, yes = {}, false
package.loaded["filetree.util.confirm"] = function(o)
  asked[#asked + 1] = o
  o.on_choice(yes)
end
local real_uis = vim.api.nvim_list_uis
local function with_ui(there)
  vim.api.nvim_list_uis = function()
    return there and { {} } or {}
  end
end

local undo = require("filetree.features.fileops.trash.undo")
local local_drive = true
require("filetree.features.fileops.trash.guard").counts_links = function()
  return local_drive
end

---`rel` with the content "OLD" goes to the trash, as a tool of the XDG trash does it.
local function trash(rel)
  local name = vim.fs.basename(rel)
  t.put(rel, { "OLD" })
  local before = undo.before(t.path(rel))
  assert(vim.uv.fs_rename(t.path(rel), t.path("data/Trash/files/" .. name)))
  t.put("data/Trash/info/" .. name .. ".trashinfo", {
    "[Trash Info]",
    "Path=" .. require("filetree.features.fileops.trash.xdg").encode(t.path(rel)),
    "DeletionDate=" .. os.date("%Y-%m-%dT%H:%M:%S"),
  })
  undo.record(t.path(rel), before)
  undo.last().platform = "linux"
end
---Press `U`; what came of it, `nil` when it never answered.
local function press()
  local got
  asked, t.said = {}, {}
  undo.restore_last(function(ok)
    got = ok
  end)
  vim.wait(5000, function()
    return not undo.busy()
  end, 5)
  return got
end
local function in_trash(name)
  return vim.fn.filereadable(t.path("data/Trash/files/" .. name)) == 1
end

-- ── nothing in the way: no question ───────────────────────────────────────────
with_ui(true)
trash("p/free")
t.eq("a free place: restored", { press(), t.cat("p/free"), #asked }, { true, "OLD", 0 })

-- ── declined ──────────────────────────────────────────────────────────────────
trash("p/file")
t.put("p/file", { "NEW" })
yes = false
t.eq("a taken place, declined: not restored", press(), false)
t.eq("... it asked once", #asked, 1)
t.eq("... naming the file", asked[1] and asked[1].body[1]:find("p/file", 1, true) ~= nil, true)
t.eq("... what lies there is untouched", t.cat("p/file"), "NEW")
t.eq("... the deleted one is still in the trash", in_trash("file"), true)
t.eq("... and still the next to undo", (undo.last() or {}).original_path, t.path("p/file"))
t.eq("... and it is said", t.heard("still in the trash"), true)
t.eq("... no restore waits or runs", undo.busy(), false)

-- ── no UI ─────────────────────────────────────────────────────────────────────
with_ui(false)
yes = true
t.eq("without a UI: declined", press(), false)
t.eq("... without a question", #asked, 0)
t.eq(
  "... nothing is lost",
  { t.cat("p/file"), in_trash("file"), #undo.history() },
  { "NEW", true, 1 }
)
with_ui(true)

-- ── accepted, with `mode = "permanent"`: the restore fails ────────────────────
mode = "permanent"
mv_fails = true
t.eq("accepted, but the restore fails: not restored", press(), false)
t.eq("... what lay there is back", { t.cat("p/file"), t.ls("p") }, { "NEW", { "file", "free" } })
t.eq("... the undo entry stays", { in_trash("file"), #undo.history() }, { true, 1 })
-- somebody writes there while the restore fails: neither is lost
after_mv = function()
  t.put("p/file", { "THIRD" })
end
t.eq("... and with a third version there by then", press(), false)
local versions = {}
for _, name in ipairs(t.ls("p")) do
  if vim.startswith(name, "file") then versions[#versions + 1] = t.cat("p/" .. name) end
end
table.sort(versions)
t.eq("... both stay", versions, { "NEW", "THIRD" })
t.eq("... and it is said where", t.heard(".replaced-"), true)
mv_fails, after_mv = false, nil
for _, name in ipairs(t.ls("p")) do
  if name:find(".replaced-", 1, true) then vim.fn.delete(t.path("p/" .. name)) end
end

-- ── ... and the restore works ──────────────────────────────────────────────────────────────────
t.eq("accepted: restored", press(), true)
t.eq("... the question said for good", asked[1].question:find("for good", 1, true) ~= nil, true)
t.eq("... nothing was sent to a trash", sent, {})
t.eq("... in the place of the other", t.cat("p/file"), "OLD")
t.eq("... nothing is left beside it", t.ls("p"), { "file", "free" })
t.eq("... and the entry left the history", #undo.history(), 0)

trash("p/name")
t.put("p/name/inner", { "IN" })
yes = false
t.eq("a folder in the way, declined: it stays", { press(), t.cat("p/name/inner") }, { false, "IN" })
yes = true
t.eq("... accepted: the file is back", { press(), t.cat("p/name") }, { true, "OLD" })

-- ── accepted, and what lies there goes to the trash ───────────────────────────
mode = nil
---The names in the folder "q", without the time in them.
local function q()
  local names = vim.tbl_map(function(name)
    return (name:gsub("%d%d%d%d%-%d%d%-%d%d %d%d%.%d%d%.%d%d", "T"))
  end, t.ls("q"))
  table.sort(names)
  return names
end
---The path of the one set aside in "q", nil when there is none.
local function aside()
  for _, name in ipairs(t.ls("q")) do
    if name:find("(replaced ", 1, true) then return t.path("q/" .. name) end
  end
end
---What lies at `path`: "file: <content>", "folder: <its names>", "link: <target>", nil.
local function what(path)
  local stat = path and vim.uv.fs_lstat(path)
  if not stat then return nil end
  if stat.type == "link" then return "link: " .. vim.uv.fs_readlink(path) end
  if stat.type == "directory" then return "folder: " .. table.concat(vim.fn.readdir(path), ",") end
  return "file: " .. table.concat(vim.fn.readfile(path), "|")
end
local kinds = {
  {
    "file: NEW",
    "note (replaced T).md",
    function()
      t.put("q/note.md", { "NEW" })
    end,
  },
  {
    "folder: inner",
    "note.md (replaced T)",
    function()
      t.put("q/note.md/inner", { "NEW" })
    end,
  },
  {
    "link: nowhere",
    "note (replaced T).md",
    function()
      assert(vim.uv.fs_symlink("nowhere", t.path("q/note.md")))
    end,
  },
}
if vim.fn.has("win32") == 1 then table.remove(kinds) end -- a symlink needs a privilege there
local NOTE = t.path("q/note.md")
---Nothing in the trash and in the history.
local function fresh()
  for _, dir in ipairs({ "q", "data/Trash/files", "data/Trash/info" }) do
    vim.fn.delete(t.path(dir), "rf")
    vim.fn.mkdir(t.path(dir), "p")
  end
  package.loaded["filetree.features.fileops.trash.undo"] = nil
  undo = require("filetree.features.fileops.trash.undo")
end
---`kind` in the place of a deleted "q/note.md".
local function taken(kind)
  fresh()
  trash("q/note.md")
  vim.fn.delete(NOTE, "rf")
  kind[3]()
end

for _, kind in ipairs(kinds) do
  local name = kind[1]
  local both = { kind[2], "note.md" }
  table.sort(both)
  system, send_how, sent = "linux", "takes", {}
  taken(kind)
  t.eq(name .. ", a trash: restored", press(), true)
  t.eq(
    "... the question said so",
    asked[1].question:find("goes to the trash", 1, true) ~= nil,
    true
  )
  t.eq("... the deleted one is back in its place, alone", { what(NOTE), q() }, {
    "file: OLD",
    { "note.md" },
  })
  t.eq("... without the program, which might delete", sent, {})
  t.eq("... the other one is the next to undo", #undo.history(), 1)
  t.eq("... U brings it back, without a question", { press(), #asked }, { true, 0 })
  t.eq("... beside the first", { q(), what(aside()), what(NOTE) }, {
    both,
    name,
    "file: OLD",
  })
  t.eq("... and that is the end: no loop", { press(), #undo.history() }, { false, 0 })

  -- the trash cannot be reached with a rename (another file system)
  taken(kind)
  local real_rename = vim.uv.fs_rename
  vim.uv.fs_rename = function(from, to, ...)
    if to:find("/data/Trash/files/", 1, true) then return nil, "EXDEV: no", "EXDEV" end
    return real_rename(from, to, ...)
  end
  t.eq(name .. ", the trash is elsewhere: restored", { press(), what(NOTE) }, { true, "file: OLD" })
  vim.uv.fs_rename = real_rename
  t.eq("... it stays beside", what(aside()), name)
  t.eq("... and is named", t.heard(aside()), true)
  t.eq("... no undo entry, no record in the trash", {
    #undo.history(),
    vim.fn.glob(t.path("data/Trash/info/*replaced*"), true, true),
  }, { 0, {} })

  -- the restore fails
  taken(kind)
  mv_fails = true
  t.eq(name .. ", the restore fails: said", press(), false)
  t.eq("... it is back in its place, alone", { what(NOTE), q() }, { name, { "note.md" } })
  t.eq("... the deleted one is in the trash, the next to undo", {
    in_trash("note.md"),
    #undo.history(),
  }, { true, 1 })
  -- ... and so does the way back: somebody wrote there meanwhile
  after_mv = function()
    t.put("q/note.md", { "THIRD" })
  end
  t.eq("... and the place is taken by then: said", press(), false)
  t.eq("... nothing is lost", { what(NOTE), what(aside()) }, { "file: THIRD", name })
  t.eq("... and it is named", t.heard(aside()), true)
  -- ... or it cannot be renamed back
  mv_fails, after_mv = false, nil
  taken(kind)
  mv_fails = true
  after_mv = function()
    vim.uv.fs_rename = function()
      return nil, "EACCES: no", "EACCES"
    end
  end
  t.eq("... and cannot be renamed back: said", press(), false)
  vim.uv.fs_rename = real_rename
  t.eq("... it stays beside, and is named", { what(NOTE), what(aside()), t.heard(aside()) }, {
    nil,
    name,
    true,
  })
  mv_fails, after_mv = false, nil

  -- Windows: the program may delete for good and say it worked
  system, send_how, sent = "windows", "deletes for good", {}
  taken(kind)
  t.eq(name .. ", Windows, no bin on the drive: restored", { press(), what(NOTE) }, {
    true,
    "file: OLD",
  })
  t.eq("... it stays beside, and is named", { what(aside()), t.heard(aside()) }, { name, true })
  t.eq("... nothing else is left there", q(), both)
  t.eq("... no undo entry for what is in no trash", #undo.history(), 0)
  if name ~= "file: NEW" then
    t.eq("... the program was not even asked", sent, {})
    t.eq(
      "... and the question said that it stays",
      asked[1].question:find("stays beside it", 1, true) ~= nil,
      true
    )
  end
end

-- ── Windows, a file: whatever the program does ────────────────────────────────
system = "windows"
for _, how in ipairs({ "refuses", "raises" }) do
  send_how = how
  taken(kinds[1])
  t.eq("the program " .. how .. ": restored", { press(), what(NOTE) }, { true, "file: OLD" })
  t.eq("... the other one stays beside, and is named", {
    what(aside()),
    q(),
    t.heard(aside()),
    #undo.history(),
  }, { "file: NEW", { kinds[1][2], "note.md" }, true, 0 })
end
for _, how in ipairs({ "takes", "takes and fails" }) do
  send_how = how
  taken(kinds[1])
  t.eq("the program " .. how .. ": restored, alone", { press(), q() }, { true, { "note.md" } })
  t.eq("... U brings the other one back", { press(), what(aside()) }, { true, "file: NEW" })
end
send_how, sent = "takes", {}
local real_link = vim.uv.fs_link
vim.uv.fs_link = function()
  return nil, "ENOTSUP: no", "ENOTSUP"
end
taken(kinds[1])
t.eq("a drive without hard links: restored", press(), true)
t.eq(
  "... the other one stays, the program is not asked",
  { what(aside()), sent },
  { "file: NEW", {} }
)
vim.uv.fs_link = real_link
local_drive = false
taken(kinds[1])
t.eq("a network drive with a letter: restored", press(), true)
t.eq(
  "... the other one stays, the program is not asked",
  { what(aside()), sent },
  { "file: NEW", {} }
)
local_drive = true
local recycle = require("filetree.features.fileops.trash.recycle")
t.eq("a network path has no trash", recycle.possible("//server/share/x"), false)
system = "wsl"
t.eq("nor a Windows drive seen from WSL", recycle.possible("/mnt/c/x"), false)

-- ── Linux: something is mounted in what lies there ────────────────────────────
system, mode = "linux", nil
if vim.uv.os_uname().sysname ~= "Linux" then
  print("n/a  mount points are read from /proc/self/mountinfo, which is Linux")
else
  local real_list, list = xdg.MOUNTINFO, t.path("mountinfo")
  xdg.MOUNTINFO = list
  ---`points` as /proc/self/mountinfo lists them, a blank and the like written in octal.
  local function mounted(points)
    local lines = {}
    for i, point in ipairs(points) do
      local escaped = point:gsub("[ \t\n\\]", function(c)
        return ("\\%03o"):format(c:byte())
      end)
      lines[i] = ("%d 1 0:%d / %s rw - tmpfs tmpfs rw"):format(30 + i, i, escaped)
    end
    vim.fn.writefile(lines, list)
  end
  local function records()
    return {
      #vim.fn.readdir(t.path("data/Trash/files")),
      #vim.fn.readdir(t.path("data/Trash/info")),
    }
  end

  -- the list has the name the folder has once it is set aside: it is written while the restore runs
  for _, case in ipairs({
    { "a mount below it", "/inner", "mounted below it" },
    { "a mount point", "", "it is a mount point" },
  }) do
    local name, below, says = case[1], case[2], case[3]
    mounted({})
    taken(kinds[2])
    after_mv = function()
      mounted({ aside() .. below })
    end
    t.eq(name .. ": the deleted one is restored", { press(), what(NOTE) }, { true, "file: OLD" })
    t.eq("... what lay there stays beside, with all in it", what(aside()), "folder: inner")
    t.eq("... and it is said why, and where it is", { t.heard(says), t.heard(aside()) }, {
      true,
      true,
    })
    t.eq("... nothing of it is in the trash, no undo entry", { records(), #undo.history() }, {
      { 0, 0 },
      0,
    })

    -- the restore fails: the folder is back in its place, and `U` can be pressed again
    mounted({})
    taken(kinds[2])
    mv_fails = true
    after_mv = function()
      mounted({ aside() .. below })
    end
    t.eq(name .. ", the restore fails", { press(), what(NOTE) }, { false, "folder: inner" })
    t.eq("... the deleted one is whole in the trash, the next to undo", {
      t.cat("data/Trash/files/note.md"),
      #undo.history(),
    }, { "OLD", 1 })
    mv_fails = false
    t.eq("... U again: restored", { press(), what(NOTE), what(aside()) }, {
      true,
      "file: OLD",
      "folder: inner",
    })
    after_mv = nil
  end

  -- a mount point cannot be renamed, so it cannot be set aside: nothing is started
  mounted({ NOTE })
  taken(kinds[2])
  local rename_of = vim.uv.fs_rename
  vim.uv.fs_rename = function(from, to, ...)
    if from == NOTE then return nil, "EBUSY: resource busy or locked", "EBUSY" end
    return rename_of(from, to, ...)
  end
  t.eq("a mount point that stays put: not restored", { press(), what(NOTE) }, {
    false,
    "folder: inner",
  })
  t.eq("... said", t.heard("could not clear the place: EBUSY"), true)
  t.eq("... the deleted one is in the trash, the next to undo", {
    t.cat("data/Trash/files/note.md"),
    #undo.history(),
  }, { "OLD", 1 })
  vim.uv.fs_rename = rename_of
  mounted({})
  t.eq("... unmounted, U again: restored", { press(), what(NOTE) }, { true, "file: OLD" })
  -- mode = "permanent": what lies there would be deleted into the mount, so nothing is started
  mode = "permanent"
  for _, case in ipairs({
    { "a mount below it", "/inner", "mounted below it" },
    { "a mount point", "", "it is a mount point" },
  }) do
    local name, below, says = case[1], case[2], case[3]
    taken(kinds[2])
    mounted({ NOTE .. below })
    t.eq("for good, " .. name .. ": not restored", { press(), what(NOTE) }, {
      false,
      "folder: inner",
    })
    t.eq("... what is in it stays, and it is said", { t.cat("q/note.md/inner"), t.heard(says) }, {
      "NEW",
      true,
    })
    t.eq("... the deleted one is in the trash, the next to undo", {
      t.cat("data/Trash/files/note.md"),
      #undo.history(),
    }, { "OLD", 1 })
    mounted({})
    t.eq("... unmounted, U again: restored", { press(), what(NOTE) }, { true, "file: OLD" })
  end
  mode = nil
  xdg.MOUNTINFO = real_list
end

-- ── macOS ─────────────────────────────────────────────────────────────────────
system = "mac"
local home = vim.env.HOME
vim.env.HOME = t.path("home")
t.put("home/.Trash/note.md", { "ANOTHER" })
t.put("q/mac/note.md", { "NEW" })
local result
recycle.put(t.path("q/mac/note.md"), function(r)
  result = r
end)
t.eq("macOS: moved into the trash of the home folder", result, { ok = true })
t.eq(
  "... beside another of its name",
  { t.cat("home/.Trash/note.md"), t.cat("home/.Trash/note.md 2") },
  {
    "ANOTHER",
    "NEW",
  }
)
vim.env.HOME = home
system = "linux"

-- ── the name beside ───────────────────────────────────────────────────────────
fresh()
local long = ("ä"):rep(120) .. ".md"
trash("long/" .. long)
t.put("long/" .. long, { "NEW" })
mode = nil
t.eq(
  "a name as long as a file name can be: restored",
  { press(), t.ls("long") },
  { true, { long } }
)

vim.api.nvim_list_uis = real_uis
t.finish("trash_undo_taken_spec")
