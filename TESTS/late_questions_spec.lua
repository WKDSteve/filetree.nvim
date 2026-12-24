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
  "D&elete it\nD&rop && go\nd\nNo\nYes\nÜ&mlaut\n&Cancel"
)
q.o.on_answer("Delete it", 1)
t.eq("the label is passed on", got, { "Delete it" })
q = question(function()
  confirm_choice("?", { "Delete it", "No" }, pick)
end)
t.eq("one that was asked for", { q.how, q.o.choices }, { "confirm", { "Delete it", "No" } })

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
else
  print("  n/a  a broken link: no symlinks here")
end

-- ── `d` ───────────────────────────────────────────────────────────────────────
local refs = require("filetree.refs")
local found, delay = {}, 0
refs.for_delete = function(_, _, cb)
  vim.defer_fn(function()
    cb(found)
  end, delay)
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

t.finish("late_questions_spec")
