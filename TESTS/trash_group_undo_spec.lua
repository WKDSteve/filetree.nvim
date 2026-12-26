-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/trash_group_undo_spec.lua -- a document and the assets that go with it are one delete for `U`: one press
-- brings all of them back, the document first, and says so once. What fails is named per path and stays in the
-- history, "Skip" passes over all of them, `max_history` never cuts such a delete, and what was deleted for good
-- is named. No trash program runs: the system's trash is a temporary XDG_DATA_HOME, the restore is one rename, so
-- this runs on any system.
--
--   nvim --clean --headless -u NONE -l TESTS/trash_group_undo_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

vim.env.XDG_DATA_HOME = t.path("data")
local real_executable = vim.fn.executable
vim.fn.executable = function(name)
  if name == "gio" then return 0 end
  return real_executable(name)
end
-- the XDG trash on every system, for the delete, the restore and what a restore replaces
local os_is = require("filetree.util.platform")
for _, name in ipairs({ "windows", "mac", "wsl" }) do
  os_is["is_" .. name] = function()
    return false
  end
end
os_is.current = function()
  return "linux"
end

local xdg = require("filetree.features.fileops.trash.xdg")
local function into_trash(path)
  local ok = vim.uv.fs_rename(path, assert(xdg.reserve(path)).file)
  return { ok = ok == true }
end
package.loaded["filetree.features.fileops.trash.platform"] = {
  available = function()
    return true
  end,
  send = function(path, cb)
    cb(into_trash(path))
  end,
}
local no_trash = {} ---@type table<string, true>  relative paths a drive without a trash holds
local when_sent ---@type fun(rel: string)?
local hold, held = {}, nil ---@type table<string, true>, fun()?  a trash run that has not answered yet
local when_typed ---@type fun()?  runs while the "no trash" question is open
local typed_asked = 0
package.loaded["filetree.features.fileops.trash.guard"] = {
  counts_links = function()
    return true
  end,
  send = function(paths, cb)
    local function run()
      cb(vim.tbl_map(function(path)
        local rel = vim.fs.normalize(path):sub(#t.work + 2)
        if no_trash[rel] then
          if when_sent then when_sent(rel) end
          return { ok = false, err = "no trash", no_trash = "put back" }
        end
        local result = into_trash(path)
        if when_sent then when_sent(rel) end
        return result
      end, paths))
    end
    local rel = vim.fs.normalize(paths[1]):sub(#t.work + 2)
    if not hold[rel] then return run() end
    held = run
  end,
}
-- the rename of the restore, out of the trash: notes what is brought back, and fails for the places in `mv_fails`
local moved, mv_fails = {}, {}
local real_rename = vim.uv.fs_rename
vim.uv.fs_rename = function(from, to, ...)
  if not from:find("/Trash/files/", 1, true) then return real_rename(from, to, ...) end
  local rel = vim.fs.normalize(to):sub(#t.work + 2)
  moved[#moved + 1] = rel
  if mv_fails[rel] then return nil, "mv: no", "EACCES" end
  return real_rename(from, to, ...)
end
-- the dialogs of `U` for a taken place: the one with "Skip" is answered from `answers`, the yes/no one with `yes`
local asked, answers, yes = {}, {}, false
-- the delete's own yes/no question is always answered yes
package.loaded["filetree.util.confirm"] = function(o)
  if o.title ~= " Undo " then return o.on_choice(true) end
  asked[#asked + 1] = { question = o.question }
  o.on_choice(yes)
end
package.loaded["filetree.util.confirm_typed"] = function(_, _, cb)
  typed_asked = typed_asked + 1
  if when_typed then when_typed() end
  cb(true)
end
package.loaded["filetree.util.confirm_choice"] = function(question, choices, cb)
  asked[#asked + 1] = { question = question, choices = choices }
  cb(table.remove(answers, 1))
end
vim.api.nvim_list_uis = function()
  return { {} }
end

local refs = require("filetree.refs")
local undo = require("filetree.features.fileops.trash.undo")
local trash = require("filetree.features.fileops.trash")

refs.setup({ on_delete = "auto", outgoing_assets = { enabled = true, on_delete = "auto" } })
trash.setup({ enabled = true, confirm = true }, t.adapter)

local DOC = "![a](assets/a.png) ![b](assets/b.png)"

---A project `name`: `doc.md` with two assets, and `index.md` linking to it.
local function project(name)
  t.put(name .. "/.luarc.json", { "{}" })
  t.put(name .. "/assets/a.png", { "A" })
  t.put(name .. "/assets/b.png", { "B" })
  t.put(name .. "/doc.md", { DOC })
  t.put(name .. "/index.md", { "[doc](doc.md)" })
end

---`d` on `rel`.
local function delete(rel)
  t.said = {}
  t.at(rel)
  trash.delete_current()
  assert(
    vim.wait(20000, function()
      return t.heard("to trash") or t.heard("Permanently deleted")
    end, 5),
    "no closing line"
  )
end
local function delete_doc(name)
  delete(name .. "/doc.md")
end

---`U`, answering the dialog with "Skip" with `...`; what the callback got.
local function press(...)
  asked, answers, moved, t.said = {}, { ... }, {}, {}
  local got
  trash.undo_last(function(ok, err, entry, restored)
    got = { ok = ok, err = err, entry = entry, restored = restored or {} }
  end)
  assert(
    vim.wait(20000, function()
      return got ~= nil and not undo.busy()
    end, 5),
    "no answer"
  )
  return got
end

local function there(rel)
  return vim.uv.fs_lstat(t.path(rel)) ~= nil
end
---Which of the three files of `name` are there.
local function files(name)
  return {
    there(name .. "/doc.md"),
    there(name .. "/assets/a.png"),
    there(name .. "/assets/b.png"),
  }
end
local ALL, NONE = { true, true, true }, { false, false, false }

local function history()
  return vim.tbl_map(function(e)
    return e.original_path:sub(#t.work + 2)
  end, undo.history())
end
---How many messages contain `text`.
local function count(text)
  local n = 0
  for _, msg in ipairs(t.said) do
    if msg:find(text, 1, true) then n = n + 1 end
  end
  return n
end
---Forget what an earlier case left in the history.
local function drain()
  local guard = 0
  while undo.last() do
    mv_fails, yes = {}, true
    press("Yes")
    yes = false
    guard = guard + 1
    assert(guard < 20, "the history does not drain")
  end
end

-- ── one `U`, three files ──────────────────────────────────────────────────────
project("one")
delete_doc("one")
t.eq("`d` takes the document and both assets", files("one"), NONE)
local entries = undo.history()
t.eq("three entries", #entries, 3)
t.eq("... of one group", {
  entries[1].group ~= nil,
  entries[1].group == entries[2].group and entries[2].group == entries[3].group,
}, { true, true })
t.eq(
  "... the document as primary, the assets as assets",
  { entries[3].role, entries[2].role, entries[1].role },
  { "primary", "asset", "asset" }
)
t.eq("... the references are on the document's entry only", {
  entries[3].refs_count,
  entries[2].refs_undo_id,
  entries[1].refs_undo_id,
}, { 1 })
t.eq("the link was marked", t.cat("one/index.md"), "[doc](REF!)")

local got = press()
t.eq("one `U`: all three are back", files("one"), ALL)
t.eq("... with their content", { t.cat("one/assets/a.png"), t.cat("one/doc.md") }, { "A", DOC })
t.eq("... the document first", moved, { "one/doc.md", "one/assets/a.png", "one/assets/b.png" })
t.eq("... the link too", t.cat("one/index.md"), "[doc](doc.md)")
t.eq("... one message for the files", { count("Restored 3 items"), count("Restored: ") }, { 1, 0 })
t.eq(
  "... the callback hears of all three",
  { got.ok, #got.restored, got.entry.role },
  { true, 3, "primary" }
)
t.eq("... and the history is empty", history(), {})

-- ── an asset that cannot come back ────────────────────────────────────────────
project("part")
delete_doc("part")
mv_fails = { ["part/assets/a.png"] = true }
got = press()
t.eq("partial: the rest comes back", files("part"), { true, false, true })
t.eq("... it is said how much", t.heard("Restored 2 of 3, open: "), true)
t.eq("... with the path and why", {
  t.heard("part/assets/a.png"),
  t.heard("mv: no"),
}, { true, true })
t.eq("... once", count("part/assets/a.png"), 1)
t.eq("... not reported as done", { got.ok, #got.restored }, { false, 2 })
t.eq("... the failed one stays in the history", history(), { "part/assets/a.png" })
mv_fails = {}
got = press()
t.eq("the next `U` brings it", { files("part"), got.ok, history() }, { ALL, true, {} })

-- ── the document cannot come back ─────────────────────────────────────────────
project("nodoc")
delete_doc("nodoc")
mv_fails = { ["nodoc/doc.md"] = true }
press()
t.eq("the assets come back all the same", files("nodoc"), { false, true, true })
t.eq("... the link stays marked", t.cat("nodoc/index.md"), "[doc](REF!)")
t.eq("... the document stays in the history", history(), { "nodoc/doc.md" })
mv_fails = {}
press()
t.eq(
  "the next `U` brings the document and its link",
  { files("nodoc"), t.cat("nodoc/index.md") },
  { ALL, "[doc](doc.md)" }
)

-- ── a taken place ─────────────────────────────────────────────────────────────
t.put("older.txt", { "OLDER" })
delete("older.txt")
t.eq("a delete of its own before", history(), { "older.txt" })

project("taken")
delete_doc("taken")
t.put("taken/assets/a.png", { "NEW" })

press("Skip")
t.eq("Skip: the delete before all of them comes back", t.cat("older.txt"), "OLDER")
t.eq("... nothing of the group was touched", { files("taken"), t.cat("taken/assets/a.png") }, {
  { false, true, false },
  "NEW",
})
t.eq("... after one question", #asked, 1)
t.eq("... with Skip to choose", asked[1].choices, { "No", "Yes", "Skip" })
local question = asked[1].question
t.eq("... which says what Skip leaves", question:find("leaves all 3", 1, true) ~= nil, true)
local ONLY_THIS = '"No" leaves only this one in the trash'
t.eq('... and what "No" leaves', question:find(ONLY_THIS, 1, true) ~= nil, true)
t.eq("... and the group is still whole", #history(), 3)

got = press()
t.eq(
  'without "Skip" the question says what "No" leaves, too',
  { asked[1].choices, asked[1].question:find(ONLY_THIS, 1, true) ~= nil },
  { nil, true }
)
t.eq("No: the others come back", files("taken"), ALL)
t.eq("... what lies at the taken place is untouched", t.cat("taken/assets/a.png"), "NEW")
t.eq("... reported per path", { t.heard("Restored 2 of 3, open: "), got.ok }, { true, false })
t.eq("... only that one stays", history(), { "taken/assets/a.png" })

yes = true
press()
yes = false
t.eq("Yes: it is replaced", t.cat("taken/assets/a.png"), "A")
t.eq("... one message", count("Restored: "), 1)
drain()

project("named")
delete_doc("named")
t.put("later.txt", { "LATER" })
delete("later.txt")
t.put("later.txt", { "NEW" })
press("No")
t.eq(
  "Skip names the document of the delete before, not one of its assets",
  asked[1].question:find("before it: [^\n]*named/doc%.md") ~= nil,
  true
)
drain()

-- ── `U` while the assets are still going ──────────────────────────────────────
project("early")
when_sent = function(rel)
  if rel == "early/assets/a.png" then
    when_sent = nil
    trash.undo_last()
  end
end
delete_doc("early")
t.eq("`U` in the middle: the document is back", there("early/doc.md"), true)
t.eq("... no further asset goes", there("early/assets/b.png"), true)
t.eq("... and it is said", t.heard("the delete was undone"), true)
press()
t.eq("... the next `U` brings the one that was gone", { files("early"), history() }, { ALL, {} })

-- ── what had no trash ─────────────────────────────────────────────────────────
project("half")
no_trash = { ["half/assets/a.png"] = true }
delete_doc("half")
t.eq("deleted for good: the delete names it", t.heard("U cannot bring back: "), true)
t.eq("... by path", t.heard("half/assets/a.png"), true)
t.eq("... and it has no entry", #history(), 2)
press()
t.eq("`U` brings the rest", files("half"), { true, false, true })
t.eq("... and names what it cannot", {
  t.heard("Restored 2 items"),
  t.heard("cannot be brought back: "),
  t.heard("half/assets/a.png"),
}, { true, true, true })

project("lostdoc")
no_trash = { ["lostdoc/doc.md"] = true }
delete_doc("lostdoc")
press()
t.eq("the document had no trash: the assets come back", files("lostdoc"), { false, true, true })
t.eq(
  "... and the document is named",
  t.heard("cannot be brought back: ") and t.heard("lostdoc/doc.md"),
  true
)
no_trash = {}
drain()

-- ── `mode = "permanent"` ──────────────────────────────────────────────────────
trash.setup({ enabled = true, confirm = true, mode = "permanent" }, t.adapter)
project("perm")
delete_doc("perm")
t.eq("permanent: no entry", history(), {})
t.eq("... and all three are named", {
  t.heard("U cannot bring back: "),
  t.heard("perm/doc.md"),
  t.heard("perm/assets/a.png"),
  t.heard("perm/assets/b.png"),
}, { true, true, true, true })
trash.setup({ enabled = true, confirm = true }, t.adapter)

-- ── the history view ──────────────────────────────────────────────────────────
project("view")
delete_doc("view")
trash.show_history()
local shown = {}
for _, win in ipairs(vim.api.nvim_list_wins()) do
  local buf = vim.api.nvim_win_get_buf(win)
  if vim.bo[buf].filetype == "filetree-trash" then
    shown = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    vim.api.nvim_win_close(win, true)
  end
end
local text = table.concat(shown, "\n")
t.eq("the history says what belongs together", {
  text:find("one delete of 3 items", 1, true) ~= nil,
  text:find("a.png [asset]", 1, true) ~= nil,
}, { true, true })
drain()

-- ── the document first, whatever was recorded first ───────────────────────────
local mixed = undo.new_group()
for _, item in ipairs({ { "order/a.png", "asset" }, { "order/doc.md", "primary" } }) do
  t.put(item[1], { "x" })
  local before = undo.before(t.path(item[1]))
  into_trash(t.path(item[1]))
  undo.record(t.path(item[1]), before, { group = mixed, role = item[2] })
end
press()
t.eq("the document comes back first", moved, { "order/doc.md", "order/a.png" })

-- ── "Skip" names what it would really undo ────────────────────────────────────
drain()
t.put("plain.txt", { "PLAIN" })
delete("plain.txt")
t.put("skipname/assets/a.png", { "OLD" })
delete("skipname/assets/a.png")
project("skipname")
delete_doc("skipname")
t.put("skipname/doc.md", { "NEW" })
t.put("skipname/assets/a.png", { "NEW" })
press("No", "No")
t.eq(
  "an older delete from another taken place of the group is not what Skip undoes",
  asked[1].question:find("before them: [^\n]*plain%.txt") ~= nil,
  true
)
vim.fn.delete(t.path("skipname/doc.md"))
vim.fn.delete(t.path("skipname/assets/a.png"))
drain()

-- ── `U` while an asset is with the trash program ──────────────────────────────
project("flight")
hold = { ["flight/assets/a.png"] = true }
t.said = {}
t.at("flight/doc.md")
trash.delete_current()
assert(
  vim.wait(20000, function()
    return held ~= nil
  end, 5),
  "the first asset was not sent"
)
got = press()
t.eq("`U` meanwhile: the document is back", { got.ok, there("flight/doc.md") }, { true, true })
t.said = {}
local answer_trash = assert(held)
hold, held = {}, nil
answer_trash()
assert(
  vim.wait(20000, function()
    return t.heard("to trash")
  end, 5),
  "no closing line"
)
t.eq("the one under way stays an entry of the delete", history(), { "flight/assets/a.png" })
t.eq("... of the same group", undo.history()[1].role, "asset")
t.eq("... the next one is left", there("flight/assets/b.png"), true)
t.eq(
  "... the one under way is named",
  t.heard("already on its way to the trash") and t.heard("flight/assets/a.png"),
  true
)
t.eq("... and what was left is no failure", t.heard("could not be trashed"), false)
press()
t.eq("the second `U` brings it", { files("flight"), history() }, { ALL, {} })

-- ── `U` asks about a taken place while the assets are still going ─────────────
project("open")
local answer_open
undo.confirm = function(_, _, cb)
  answer_open = cb
end
when_sent = function(rel)
  if rel == "open/assets/a.png" then
    when_sent = nil
    t.put("open/doc.md", { "NEW" })
    trash.undo_last()
  end
end
delete_doc("open")
t.eq("nothing more goes while the question is open", there("open/assets/b.png"), true)
assert(answer_open, "no question")
answer_open(true)
assert(vim.wait(20000, function()
  return not undo.busy()
end, 5))
undo.confirm = nil
drain()

-- ... and with "Skip" the delete goes on
t.put("before.txt", { "BEFORE" })
delete("before.txt")
project("goon")
undo.confirm = function(_, _, cb)
  answer_open = cb
end
answer_open = nil
hold = { ["goon/assets/a.png"] = true }
t.said = {}
t.at("goon/doc.md")
trash.delete_current()
assert(
  vim.wait(20000, function()
    return held ~= nil
  end, 5),
  "the first asset was not sent"
)
t.put("goon/doc.md", { "NEW" })
trash.undo_last()
assert(answer_open, "no question")
answer_open(false, true)
answer_trash = assert(held)
hold, held = {}, nil
answer_trash()
assert(
  vim.wait(20000, function()
    return t.heard("to trash") and not undo.busy()
  end, 5),
  "no closing line"
)
undo.confirm = nil
t.eq('after "Skip" the rest of the assets goes', there("goon/assets/b.png"), false)
vim.fn.delete(t.path("goon/doc.md"))
drain()

-- ── no trash for an asset, and `U` came first ─────────────────────────────────
project("gone1")
no_trash = { ["gone1/assets/a.png"] = true }
when_sent = function(rel)
  if rel == "gone1/assets/a.png" then
    when_sent = nil
    trash.undo_last()
  end
end
typed_asked = 0
delete_doc("gone1")
t.eq("`U` before the question: it is not asked", typed_asked, 0)
t.eq("... and the asset is left", files("gone1"), ALL)

project("gone2")
no_trash = { ["gone2/assets/a.png"] = true }
when_typed = function()
  when_typed = nil
  trash.undo_last()
end
typed_asked = 0
delete_doc("gone2")
t.eq("`U` while the question is open: it was asked", typed_asked, 1)
t.eq("... and a yes deletes nothing any more", files("gone2"), ALL)
t.eq("... without calling that a failed delete", t.heard("Trash failed"), false)
no_trash = {}
drain()

-- ── a large group whose restores all fail at once ─────────────────────────────
local many = undo.new_group()
local config_get = require("filetree.config").get
require("filetree.config").get = function()
  return { features = { trash = { max_history = 0 } } }
end
for i = 1, 3000 do
  local role = i == 1 and "primary" or "asset"
  undo.record(t.path("many/" .. i), nil, { group = many, role = role })
end
got = nil
t.said = {}
undo.restore_last(function(ok, _, _, restored)
  got = { ok, restored and #restored }
end)
t.eq("thousands that cannot come back: it answers", got, { false, 0 })
t.eq("... and the queue is free for the next `U`", undo.busy(), false)
require("filetree.config").get = config_get
package.loaded["filetree.features.fileops.trash.undo"] = nil
undo = require("filetree.features.fileops.trash.undo")

-- ── `max_history` cuts no group ───────────────────────────────────────────────
local cap = 2
require("filetree.config").get = function()
  return { features = { trash = { max_history = cap } } }
end
local function record(rel, group, role)
  undo.record(t.path(rel), nil, group and { group = group, role = role } or nil)
end
local function group_of_three(prefix)
  local group = undo.new_group()
  record(prefix .. "doc", group, "primary")
  record(prefix .. "a", group, "asset")
  record(prefix .. "b", group, "asset")
end
record("s1")
group_of_three("g-")
t.eq("a group larger than the cap stays whole", history(), { "g-b", "g-a", "g-doc" })
record("s2")
t.eq("... and leaves whole", history(), { "s2" })

cap = 4
record("s3")
group_of_three("h-")
t.eq("older single deletes go first", history(), { "h-b", "h-a", "h-doc", "s3" })
record("s4")
t.eq("... one by one", history(), { "s4", "h-b", "h-a", "h-doc" })
record("s5")
t.eq("... then the group, whole", history(), { "s5", "s4" })

t.finish("trash_group_undo_spec")
