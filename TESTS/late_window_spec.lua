-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, duplicate-set-field
-- TESTS/late_window_spec.lua -- an answer that comes after another window was entered belongs to the window it was asked
-- in: the terminal of `shell_run` opens beside it and leaves the focus alone, a reference opens in it and replaces the
-- buffer of no other one, and the list of references does not open under somebody who has gone on.
--
--   nvim --clean --headless -u NONE -l TESTS/late_window_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

local api = vim.api
vim.o.hidden, vim.o.swapfile = true, false
require("filetree").adapter = function()
  return t.adapter
end
t.put("a.md", { "one", "two" })
t.at("a.md")

---Two windows side by side, the current one is `asked`.
---@return integer asked
---@return integer other
local function layout()
  vim.cmd("silent! tabonly | silent! only")
  api.nvim_win_set_buf(0, api.nvim_create_buf(true, false))
  local asked = api.nvim_get_current_win()
  vim.cmd("botright vnew")
  local other = api.nvim_get_current_win()
  api.nvim_set_current_win(asked)
  return asked, other
end

-- ── shell_run ─────────────────────────────────────────────────────────────────
local submit
package.loaded["ui.kit"] = {
  input = function(o)
    submit = o.on_submit
  end,
}
local jobs = {}
local real_jobstart = vim.fn.jobstart
vim.fn.jobstart = function(cmd)
  jobs[#jobs + 1] = { cmd = cmd, buf = api.nvim_get_current_buf() }
  return 1
end
local shell_run = require("filetree.features.system.shell_run")
shell_run.setup({ enabled = true, keymap = false }, t.adapter)

local asked = layout()
local other
shell_run.run()
submit("here")
t.eq("shell_run: who stayed gets the focus in the split", {
  api.nvim_get_current_buf() == jobs[1].buf,
  api.nvim_get_current_win() ~= asked,
}, { true, true })

asked, other = layout()
shell_run.run()
api.nvim_set_current_win(other)
submit("elsewhere")
local win = vim.fn.bufwinid(jobs[2].buf)
t.eq("... who went to another window keeps it", api.nvim_get_current_win(), other)
t.eq(
  "... the command runs in a split of its own",
  win ~= -1 and win ~= asked and win ~= other,
  true
)
t.eq(
  "... in the column of the window it was asked in",
  api.nvim_win_get_position(win)[2],
  api.nvim_win_get_position(asked)[2]
)

asked, other = layout()
shell_run.run()
api.nvim_win_close(asked, true)
submit("closed")
t.eq("... and also when that window is closed", {
  api.nvim_get_current_win() == other,
  vim.fn.bufwinid(jobs[3].buf) ~= -1,
}, { true, true })
vim.fn.jobstart = real_jobstart

-- ── :Filetree references ──────────────────────────────────────────────────────
local listed ---@type fun(ref: table)?
package.loaded["filetree.util.select"] = function(items, _, on_choice)
  listed = function()
    on_choice(items[1], 1)
  end
end
local counted
require("filetree.refs.settled").run = function(_, run)
  run(true)
end
require("filetree.refs.usage").count = function(paths, _, cb)
  counted = function()
    local ref = { file = t.path("a.md"), line = 2, text = "two" }
    cb({ [paths[1]] = { count = 1, refs = { ref } } }, { providers = { "markdown" } })
  end
end
local report = require("filetree.refs.report")
local function ask()
  listed, counted = nil, nil
  report.references(t.path("a.md"), { view = "popup" })
end
local function shown(w)
  return vim.fs.basename(api.nvim_buf_get_name(api.nvim_win_get_buf(w)))
end

asked, other = layout()
ask()
counted()
api.nvim_set_current_win(other)
listed()
t.eq("references: the file opens in the window it was asked in", {
  shown(asked),
  shown(other),
  api.nvim_get_current_win() == asked,
  api.nvim_win_get_cursor(asked)[1],
}, { "a.md", "", true, 2 })

asked, other = layout()
ask()
counted()
api.nvim_win_close(asked, true)
listed()
t.eq(
  "... and in no other one when that is closed",
  { shown(other), t.heard("a.md:2") },
  { "", true }
)

asked, other = layout()
ask()
counted()
api.nvim_win_set_buf(asked, api.nvim_create_buf(true, false))
listed()
t.eq("... nor over a buffer that came since", { shown(asked), shown(other) }, { "", "" })

other = select(2, layout())
ask()
api.nvim_set_current_win(other)
counted()
t.eq(
  "... no list opens under who has gone on",
  { listed, api.nvim_get_current_win() == other, t.heard("not listed since you moved on") },
  { nil, true, true }
)

layout()
ask()
local get_mode = api.nvim_get_mode
api.nvim_get_mode = function()
  return { mode = "i", blocking = false }
end
counted()
api.nvim_get_mode = get_mode
t.eq("... or is typing", listed, nil)

t.finish("late_window_spec")
