-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/late_questions_spec.lua -- a question that deletes or overwrites and comes when some work is done (a scan, a
-- search, the restore before it) goes through `dialog.ask`: that one waits behind an open dialog and ignores letters
-- and digits right after it opens. No button of it is picked with `d`. (The one of `:Filetree ask`: native_ai_spec.)
--
--   nvim --clean --headless -u NONE -l TESTS/late_questions_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
package.loaded["filetree.util.confirm_choice"] = nil -- the real one here

local dialog = require("lib.nvim.ui.dialog")
local shown ---@type { how: "ask"|"confirm", o: table }?
for _, how in ipairs({ "ask", "confirm" }) do
  dialog[how] = function(o)
    shown = { how = how, o = o }
  end
end
---Wait for the question `start` leads to.
local function question(start)
  shown = nil
  start()
  assert(
    vim.wait(5000, function()
      return shown ~= nil
    end, 5),
    "no question"
  )
  return shown
end

-- ── the buttons ───────────────────────────────────────────────────────────────
local confirm_choice = require("filetree.util.confirm_choice")
local got = {}
local function pick(choice)
  got[#got + 1] = choice
end
local q = question(function()
  confirm_choice("?", { "Delete it", "Drop & go", "d", "No", "Yes", "Ümlaut", "Cancel" }, pick, {
    unprompted = true,
    default = 7,
  })
end)
t.eq("how it is asked", { q.how, q.o.default }, { "ask", 7 })
t.eq(
  "a key for each button, never `d`",
  q.o.choices,
  "D&elete it\nD&rop && go\nd\n&No\nYes\nÜ&mlaut\n&Cancel"
)
q.o.on_answer("Delete it", 1)
t.eq("the label is passed on", got, { "Delete it" })
q = question(function()
  confirm_choice("?", { "Delete it", "No" }, pick)
end)
t.eq("one that was asked for", { q.how, q.o.choices }, { "confirm", "D&elete it\n&No" })

-- ── move: Overwrite ───────────────────────────────────────────────────────────
t.put("from/a", { "NEW" })
t.put("to/a", { "OLD" })
t.at("from/a")
local move = require("filetree.features.fileops.move")
move.setup({ enabled = true, use_safety = false, keymap = false }, t.adapter)
q = question(function()
  move.move(t.path("to"))
end)
t.eq("move onto a taken name", q.how, "ask")

-- ── repair of a link: delete it instead ───────────────────────────────────────
if vim.uv.fs_symlink(t.path("nowhere"), t.path("from/link")) then
  local link_create = require("filetree.features.fileops.link_create")
  link_create.setup({ enabled = true }, t.adapter)
  q = question(function()
    link_create.repair(t.path("from/link"))
  end)
  t.eq("a broken link: the delete is not focused", { q.how, q.o.default }, { "ask", 2 })

  -- ... one was found: a list, the real one here
  package.loaded["gopath.resolvers.common.tailsearch"] = {
    sanitize = vim.fs.basename,
    cache_lookup = function()
      return { t.path("to/a") }
    end,
  }
  local modal = require("lib.nvim.ui.kit.modal")
  local function lists()
    return #vim.tbl_filter(function(win)
      return vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "lib-kit-chooser"
    end, vim.api.nvim_list_wins())
  end
  local function press(keys)
    vim.api.nvim_feedkeys(vim.keycode(keys), "xt", false)
  end
  local function broken()
    return vim.uv.fs_lstat(t.path("from/link")) ~= nil
      and vim.uv.fs_stat(t.path("from/link")) == nil
  end
  local done = modal.hold()
  link_create.repair(t.path("from/link"))
  vim.wait(250)
  t.eq("candidates for it: the list waits behind an open dialog", lists(), 0)
  done()
  vim.wait(5000, function()
    return lists() == 1
  end, 5)
  t.eq("... and comes after it", lists(), 1)
  press("k")
  press("<CR>")
  press("ggd")
  press("<CR>")
  t.eq("... a key pressed as it opens picks nothing", { lists(), broken() }, { 1, true })
  press("G")
  vim.wait(550) -- lib's dialogs ignore letters and digits for 500 ms
  press("<CR>")
  t.eq("... Enter leaves the link alone", { lists(), broken() }, { 0, true })
  link_create.repair(t.path("from/link"))
  -- the list left just now holds the next one back until its answer has run
  vim.wait(5000, function()
    return lists() == 1
  end, 5)
  t.eq("... the last item is focused", vim.api.nvim_win_get_cursor(0)[1], 3)
  vim.wait(550)
  press("k")
  press("k")
  press("<CR>")
  t.eq("... a candidate that is picked is taken", { lists(), broken() }, { 0, false })
else
  print("  n/a  a broken link: no symlinks here")
end

-- ── references of what was moved ──────────────────────────────────────────────
q = question(function()
  require("filetree.refs.ui").apply_with_confirmation(
    { { file = t.path("to/a"), lnum = 1, raw = "x", provider = "markdown" } },
    { mode = "ask" }
  )
end)
t.eq("update them: leave as-is is focused", { q.how, q.o.default }, { "ask", 4 })
t.eq("... which is the last one", vim.endswith(q.o.choices:gsub("&", ""), "Leave as-is"), true)

-- ── `d` ───────────────────────────────────────────────────────────────────────
local refs = require("filetree.refs")
-- the clock is a stand-in: on a busy machine a quick scan can take longer than the time that counts as late
local found, delay, clock = {}, 0, 0
local note, staying ---@type string|nil, string[]|nil
local real_now = vim.uv.now
vim.uv.now = function()
  return clock
end
refs.for_delete = function(_, _, cb)
  vim.schedule(function()
    clock = clock + delay
    cb(found, false, note, staying)
  end)
end
refs.outgoing_assets = function(_, _, cb)
  cb({})
end
local platform = require("filetree.features.fileops.trash.platform")
platform.available = function()
  return true
end
local trash = require("filetree.features.fileops.trash")
trash.setup({ enabled = true, confirm = true }, t.adapter)
q = question(trash.delete_current)
t.eq("`d`, a quick scan: asked at once", q.how, "confirm")
delay = 400
q = question(trash.delete_current)
t.eq("`d`, a slow scan", q.how, "ask")
delay = 0
found = { { file = t.path("to/a"), lnum = 1, raw = "x", provider = "markdown" } }
refs.mode = function()
  return "ask"
end
q = question(trash.delete_current)
t.eq("`d` with references", { q.how, q.o.default }, { "ask", 4 })
t.eq("... `dd` deletes nothing", q.o.choices:lower():find("&d", 1, true), nil)
refs.mode = function()
  return "auto"
end
delay = 400
q = question(trash.delete_current)
t.eq("`d`, a slow scan, references are cleaned up unasked", q.how, "ask")
vim.uv.now = real_now

-- ... code that goes on referring to it is named in the question
delay, found, staying = 0, {}, { "x.py" }
q = question(trash.delete_current)
t.eq(
  "`d` on a file that code refers to",
  vim.inspect(q.o):find("1 file still refers to it and will not be changed: x.py", 1, true) ~= nil,
  true
)
note, staying = "NOTE", { "a.py", "b.py", "c.py", "d.py", "e.py" }
q = question(trash.delete_current)
t.eq(
  "... five of them",
  vim.inspect(q.o):find(
    "5 files still refer to it and will not be changed: a.py, b.py, c.py and 2 more; NOTE",
    1,
    true
  ) ~= nil,
  true
)
refs.mode = function()
  return "ask"
end
found = { { file = t.path("to/a"), lnum = 1, raw = "x", provider = "markdown" } }
q = question(trash.delete_current)
t.eq(
  "... beside links that can be marked",
  vim.inspect(q.o):find("5 files still refer to it", 1, true) ~= nil,
  true
)
note, staying = nil, nil

-- ── `d` on several ─────────────────────────────────────────────────────────────
delay, found = 0, {}
local real_input = dialog.input
local searched = 0 -- reference and asset searches started
for _, name in ipairs({ "for_delete", "outgoing_assets" }) do
  local real = refs[name]
  refs[name] = function(...)
    searched = searched + 1
    return real(...)
  end
end
local UNCHECKED = '\n"Delete all at once" does not check references.'
---`d` on two files, "Delete all at once"; the question after that, if one comes.
local function all_at_once(mode, dry_run)
  trash.setup({ enabled = true, confirm = true, mode = mode, dry_run = dry_run }, t.adapter)
  t.put("several/a", { "A" })
  t.put("several/b", { "B" })
  local first = question(function()
    trash.delete_current({ paths = { t.path("several/a"), t.path("several/b") } })
  end)
  shown = nil
  first.o.on_answer("Delete all at once", 1)
  return first, shown
end
platform.send_batch = function(paths, cb)
  cb(vim.tbl_map(function(path)
    return { ok = os.remove(path) }
  end, paths))
end
local several, typed = all_at_once("trash")
t.eq("`dd` on several: cancel is focused", { several.how, several.o.default }, { "ask", 3 })
t.eq("... no button has the `d`", several.o.choices:lower():find("&d", 1, true), nil)
t.eq("... to the trash without a second question", typed, nil)
t.eq(
  "... the question says that nothing is looked up",
  several.o.question,
  "Move 2 items to trash" .. UNCHECKED
)
t.eq("... and nothing is", searched, 0)
several, typed = all_at_once("permanent")
t.eq("for good: the question says so", several.o.question:find("Permanently", 1, true), 1)
t.eq("... and that nothing is looked up", vim.endswith(several.o.question, UNCHECKED), true)
t.eq("... and one more comes", typed and { typed.how, typed.o.kind }, { "ask", "danger" })
t.eq("... nothing is gone yet", t.ls("several"), { "a", "b" })
for _, word in ipairs({ "d", "delete" }) do
  dialog.input = function(_, cb)
    cb(word)
  end
  typed.o.on_answer("Delete …", 2)
  t.eq("... typed " .. word, t.ls("several"), word == "d" and { "a", "b" } or {})
end
dialog.input = real_input
typed = select(2, all_at_once("permanent", true))
t.eq("a dry run needs no word", typed, nil)

-- `confirm = false`: no question, and nothing is looked up either, for one file or several
-- (for good here: one path through the trash would start the real trash program)
trash.setup({ enabled = true, confirm = false, mode = "permanent", dry_run = false }, t.adapter)
for _, names in ipairs({ { "a" }, { "a", "b" } }) do
  local paths = {}
  for _, name in ipairs(names) do
    t.put("off/" .. name, { name })
    paths[#paths + 1] = t.path("off/" .. name)
  end
  shown, searched = nil, 0
  trash.delete_current({ paths = paths })
  vim.wait(5000, function()
    return #t.ls("off") == 0
  end, 5)
  t.eq(
    "`confirm = false`, " .. #names .. ": gone unasked, unsearched",
    { #t.ls("off"), shown, searched },
    { 0, nil, 0 }
  )
end
trash.setup({ enabled = true, confirm = true, mode = "trash", dry_run = false }, t.adapter)

-- ── `U` that had to wait ──────────────────────────────────────────────────────
vim.api.nvim_list_uis = function()
  return { {} }
end
local undo = require("filetree.features.fileops.trash.undo")
undo.record(t.path("from/a"), undo.before(t.path("from/a")))
q = question(undo.restore_last)
t.eq("`U`: asked at once", q.how, "confirm")
undo.restore_last()
local first = q
q = question(function()
  first.o.on_answer(false)
end)
t.eq("a second `U` behind it", q.how, "ask")
q.o.on_answer(false)
undo.record(t.path("to/a"), undo.before(t.path("to/a")))
first = question(undo.restore_last)
undo.restore_last()
q = question(function()
  first.o.on_answer(nil)
end)
t.eq("... with a third answer", { first.how, q.how, q.o.default }, { "confirm", "ask", 1 })
q.o.on_answer(nil)
-- one delete in the history: two answers, another dialog
package.loaded["filetree.features.fileops.trash.undo"] = nil
undo = require("filetree.features.fileops.trash.undo")
undo.record(t.path("to/a"), undo.before(t.path("to/a")))
first = question(undo.restore_last)
undo.restore_last()
q = question(function()
  first.o.on_answer(nil)
end)
t.eq("... with nothing to skip to", { first.how, q.how }, { "confirm", "ask" })
q.o.on_answer(nil)

t.finish("late_questions_spec")
