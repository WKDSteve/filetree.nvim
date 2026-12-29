-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/native_width_spec.lua -- the key `e` of the own tree: it cycles a side tree through three
-- widths (about 1/6 and 2/6 of the editor, then as wide as the longest visible name needs, never wider
-- than the editor leaves room for) and wraps to the first. The step is kept per tab (a tab has one
-- view) and a reopened window gets the width it had. The widths themselves are pure (`native.width`).
--
--   nvim --clean --headless -u NONE -l TESTS/native_width_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local LONG = "a_name_so_long_that_the_default_width_of_the_tree_cannot_show_it.lua"
local T = dofile(here .. "/native_drive.lua")({
  name = "native_width_spec",
  files = { "README.md", LONG, "lua/mod/a.lua" },
})
local eq, ok = T.eq, T.ok

-- ── the widths, pure ───────────────────────────────────────────────────────────
local width = require("filetree.native.width")
eq("step 1 is 1/6 of the editor", width.target(1, 120, 10), 20)
eq("step 2 is 2/6 of the editor", width.target(2, 120, 10), 40)
eq("step 3 is what the longest name needs", width.target(3, 120, 70), 70)
eq("... never narrower than step 2", width.target(3, 120, 10), 40)
eq("... and never wider than the editor leaves room for", width.target(3, 120, 500), 118)
eq("the cycle goes 1 -> 2 -> 3", { width.next_step(1), width.next_step(2) }, { 2, 3 })
eq("... wraps to 1", width.next_step(3), 1)
eq("... and starts at 1", width.next_step(nil), 1)

-- ── in a real tree ─────────────────────────────────────────────────────────────
-- (a headless run keeps its 80x24 grid, so the editor is 80 columns wide: steps of 13 and 26)
local columns = vim.o.columns
local step1 = width.target(1, columns, 0)
local step2 = width.target(2, columns, 0)

local view = require("filetree.native").current()
ok("the cycle is an action of the table", view.actions:get("cycle_width") ~= nil)
eq("... on the key e", view.actions:get("cycle_width").key, "e")

T.tree()
local win = T.adapter.get_winid()
local function tree_width()
  return vim.api.nvim_win_get_width(win)
end
local function pressed()
  T.tree()
  T.feed("e")
  return tree_width()
end

eq("the first e: step 1", pressed(), step1)
eq("the second e: step 2", pressed(), step2)
local long = vim.fn.strdisplaywidth(LONG)
local third = pressed()
ok("the third e shows the longest name whole", third >= long and third <= columns - 2)
eq("the view keeps the step", view._width_step, 3)
eq("the fourth e wraps to step 1", pressed(), step1)

-- the step survives a refresh and a close/open of the window
pressed() -- step 2
view:refresh()
T.settle()
eq("a refresh keeps the width", tree_width(), step2)
T.adapter.close()
T.adapter.open_cwd()
win = T.adapter.get_winid()
eq("a reopened tree gets the width it had", tree_width(), step2)
eq("... and goes on with the next step", pressed(), third)

-- another tab has its own view and its own step
vim.cmd("tabnew")
T.adapter.open_cwd()
win = T.adapter.get_winid()
local other = require("filetree.native").current()
ok("the second tab has a view of its own", other ~= view)
eq("... that starts its cycle at step 1", pressed(), step1)
vim.cmd("tabclose")
win = view.win
eq("the first tab keeps its step", view._width_step, 3)

-- a tree that is no side window has no width to cycle
local step = view:cycle_width()
ok("a docked tree cycles", step ~= nil)
view.position = "float"
eq("a floating tree does not", view:cycle_width(), nil)
view.position = "left"

-- the float draws our border until 'winborder' is set
if vim.fn.exists("&winborder") == 1 then
  local winborder, seen = vim.o.winborder, {}
  for _, option in ipairs({ "", "double" }) do
    vim.o.winborder = option
    view:open("float")
    seen[#seen + 1] = vim.api.nvim_win_get_config(view.win).border[1]
    view:close()
  end
  vim.o.winborder = winborder
  eq("the border of the float", seen, { "╭", "╔" })
end

T.finish()
