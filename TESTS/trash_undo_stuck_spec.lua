-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, duplicate-set-field
-- TESTS/trash_undo_stuck_spec.lua -- an entry that cannot be brought back (here: its item is gone from the
-- trash) does not hold up the deletes before it: it is said, and the entry and what is left of it stay. The
-- trash is a temporary XDG_DATA_HOME and the restore is one rename, so this runs on any system.
--
--   nvim --clean --headless -u NONE -l TESTS/trash_undo_stuck_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

vim.env.XDG_DATA_HOME = t.path("data")
local real_executable = vim.fn.executable
vim.fn.executable = function(name)
  if name == "gio" then return 0 end
  return real_executable(name)
end

-- whether each question was guarded against keys already on their way
local asked = {}
package.loaded["filetree.util.confirm"] = function(o)
  asked[#asked + 1] = o.unprompted == true
  o.on_choice(false)
end
package.loaded["filetree.util.confirm_choice"] = function(_, _, cb, opts)
  asked[#asked + 1] = opts.unprompted == true
  cb("No")
end
vim.api.nvim_list_uis = function()
  return { {} }
end

local undo = require("filetree.features.fileops.trash.undo")
local xdg = require("filetree.features.fileops.trash.xdg")

local items = {} ---@type table<string, table>

---`rel` with its own name as content goes to the trash.
local function trash(rel, tag)
  t.put(rel, { rel })
  local before = undo.before(t.path(rel))
  local item = assert(xdg.reserve(t.path(rel)))
  assert(vim.uv.fs_rename(t.path(rel), item.file))
  undo.record(t.path(rel), before, tag)
  undo.last().platform = "linux"
  items[rel] = item
end
---Press `U`: whether something came back, and what (relative).
local function press()
  t.said = {}
  local ok, which
  undo.restore_last(function(o, _, entry)
    ok, which = o, entry and entry.original_path:sub(#t.work + 2)
  end)
  vim.wait(5000, function()
    return not undo.busy()
  end, 5)
  return { ok, which }
end
local function history()
  return vim.tbl_map(function(e)
    return e.original_path:sub(#t.work + 2)
  end, undo.history())
end
---The item of `rel` leaves the trash, its record stays.
local function lose(rel)
  assert(vim.uv.fs_rename(items[rel].file, items[rel].file .. ".away"))
end

trash("p/oldest")
trash("p/older")
trash("p/newer")
lose("p/newer")

t.eq("the newest cannot come back: the one before does", press(), { true, "p/older" })
t.eq("... with its content", t.cat("p/older"), "p/older")
t.eq(
  "... it is said which one stayed",
  t.heard("p/newer stays in the history and in the trash"),
  true
)
t.eq("... its entry stays", history(), { "p/newer", "p/oldest" })
t.eq("... and its record", vim.uv.fs_lstat(items["p/newer"].info) ~= nil, true)

t.eq("the next U goes past it again", press(), { true, "p/oldest" })
t.eq("... and it is still there", history(), { "p/newer" })

t.eq("nothing before it: the failure is the answer", press(), { false, "p/newer" })
t.eq("... without going on", t.heard("Going on"), false)
t.eq("... and it is kept", history(), { "p/newer" })

assert(vim.uv.fs_rename(items["p/newer"].file .. ".away", items["p/newer"].file))
t.eq("once the cause is gone it comes back", { press(), t.cat("p/newer") }, {
  { true, "p/newer" },
  "p/newer",
})

---Every entry goes off the history: the next case starts with an empty one.
local function forget_all()
  local config = require("filetree.config")
  local get = config.get
  config.get = function()
    return { features = { trash = { max_history = 1 } } }
  end
  trash("flush/one")
  press()
  config.get = get
end

-- the question the next one brings up comes unasked: keys being typed must not answer it
trash("q/older")
trash("q/newer")
lose("q/newer")
t.put("q/older", { "NOW" })
asked = {}
press()
t.eq("asked after going on: guarded against typed keys", asked, { true })
trash("q/last")
t.put("q/last", { "NOW" })
asked = {}
press()
t.eq("asked right after the key: not held back", asked, { false })
forget_all()

---`trash`, but an hour ago: two deletes of one path are told apart by their time.
local function trash_earlier(rel)
  local time, date = os.time, os.date
  os.time = function(at)
    return at and time(at) or time() - 3600
  end
  os.date = function(format, at)
    return date(format, at or time() - 3600)
  end
  trash(rel)
  os.time, os.date = time, date
end

-- an older delete of the same path is not put where the newer one belongs
trash_earlier("v/other")
trash_earlier("v/same")
trash("v/same")
lose("v/same")
t.eq("the newer of one path fails: the older of it stays too", press(), { true, "v/other" })
t.eq("... nothing at the path", vim.uv.fs_lstat(t.path("v/same")), nil)
t.eq("... both are kept", history(), { "v/same", "v/same" })
t.eq("... nothing else is left: the newer one's failure", press(), { false, "v/same" })
t.eq(
  "... and it is said why the older one stayed",
  t.heard("earlier delete from the same place"),
  true
)
t.eq("... still nothing there", vim.uv.fs_lstat(t.path("v/same")), nil)
forget_all()
forget_all()

-- a file deleted first, then the folder it was in: the folder is not made anew for the file
trash_earlier("x/other")
trash_earlier("x/dir/file")
t.put("x/dir/keep", { "" })
local folder = assert(xdg.reserve(t.path("x/dir")))
local before = undo.before(t.path("x/dir"))
assert(vim.uv.fs_rename(t.path("x/dir"), folder.file))
undo.record(t.path("x/dir"), before)
undo.last().platform = "linux"
assert(vim.uv.fs_rename(folder.file, folder.file .. ".away"))
t.eq("the folder fails: what was inside it stays too", press(), { true, "x/other" })
t.eq("... no folder is made", vim.uv.fs_lstat(t.path("x/dir")), nil)
t.eq("... both are kept", history(), { "x/dir", "x/dir/file" })
forget_all()
forget_all()

-- the same for items deleted together
trash_earlier("w/other")
trash_earlier("w/doc")
local pair = undo.new_group()
trash("w/doc", { group = pair, role = "primary" })
lose("w/doc")
t.eq("a group that fails bars its places", press(), { true, "w/other" })
t.eq("... the older one of the path stays", vim.uv.fs_lstat(t.path("w/doc")), nil)
forget_all()
forget_all()

-- `gio` cut off by the time limit: what it did is not known, so U stops there
do
  trash("y/older")
  trash("y/newer")
  local rename = vim.uv.fs_rename
  -- as after a `gio` that had already moved the item when it was cut off
  vim.uv.fs_rename = function()
    return nil, "ENOENT: no such file or directory", "ENOENT"
  end
  local executable, run = vim.fn.executable, undo._run
  vim.fn.executable = function(name)
    if name == "gio" then return 1 end
    return executable(name)
  end
  undo._run = function(_, cb)
    cb(false, "gio did not finish within 120 s", 124)
  end
  t.eq("gio ran out of time: U does not go on", press(), { false, "y/newer" })
  t.eq("... both are kept", history(), { "y/newer", "y/older" })
  vim.fn.executable, undo._run, vim.uv.fs_rename = executable, run, rename
  forget_all()
  forget_all()
end

-- items deleted together
trash("g/before")
local group = undo.new_group()
trash("g/doc", { group = group, role = "primary" })
trash("g/asset", { group = group, role = "asset" })
lose("g/doc")
lose("g/asset")
t.eq("a group of which nothing comes back: the one before does", press(), { true, "g/before" })
t.eq("... the group is kept", #history(), 2)

-- more in a row than the stack would take, were each one a call inside the last
require("filetree.config").get = function()
  return { features = { trash = { max_history = 0 } } }
end
trash("many/first")
for i = 1, 1500 do
  undo.record(t.path("many/gone" .. i), nil)
  undo.last().platform = "linux"
end
t.eq("many that cannot come back are passed one by one", press(), { true, "many/first" })

-- an emptied trash: one notice, not one for every delete
forget_all()
forget_all()
trash("z/first")
for i = 1, 30 do
  undo.record(t.path("z/gone" .. i), nil)
  undo.last().platform = "linux"
end
press()
t.eq("thirty that cannot come back: said once, then what did", #t.said, 2)
t.eq("... how many", t.heard("30 deletes could not be brought back"), true)
t.eq("... which, and not all of them", t.heard("and 25 more"), true)
press()
t.eq("nothing else left: one notice", #t.said, 1)

t.finish("trash_undo_stuck_spec")
