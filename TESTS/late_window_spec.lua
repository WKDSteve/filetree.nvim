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
-- a second tab page: whoever went there keeps it, the terminal goes to the tab page it was asked in
local function tab_of(job)
  local w = job and vim.fn.win_findbuf(job.buf)[1]
  return w and api.nvim_win_get_tabpage(w)
end
for _, case in ipairs({
  {
    "its window is closed",
    function(w)
      api.nvim_win_close(w, true)
    end,
  },
  {
    "its window shows another buffer",
    function(w)
      api.nvim_win_set_buf(w, api.nvim_create_buf(true, false))
    end,
  },
  { "its window stayed", function() end },
}) do
  asked = layout()
  local home = api.nvim_get_current_tabpage()
  shell_run.run()
  vim.cmd("tabnew")
  local away = api.nvim_get_current_win()
  case[2](asked)
  local n = #jobs
  submit("two tabs")
  t.eq("another tab page, " .. case[1] .. ": the command runs", #jobs, n + 1)
  t.eq("... in the tab page it was asked in", tab_of(jobs[n + 1]) == home, true)
  t.eq("... and the focus stays", api.nvim_get_current_win(), away)
end

-- asked in a floating tree, which cannot be split
do
  layout()
  local home = api.nvim_get_current_tabpage()
  local float = api.nvim_open_win(
    api.nvim_create_buf(false, true),
    true,
    { relative = "editor", row = 1, col = 1, width = 20, height = 5 }
  )
  shell_run.run()
  vim.cmd("tabnew")
  local away = api.nvim_get_current_win()
  local n = #jobs
  submit("float")
  t.eq("asked in a float, another tab page: the command runs in the asking one", {
    #jobs == n + 1 and tab_of(jobs[n + 1]) == home,
    api.nvim_get_current_win() == away,
  }, { true, true })
  api.nvim_win_close(float, true)
end

-- the tab page that asked is gone: nothing runs anywhere else, and it says so
do
  layout()
  vim.cmd("tabnew")
  local home = api.nvim_get_current_tabpage()
  shell_run.run()
  vim.cmd("tabfirst")
  vim.cmd("tabclose " .. api.nvim_tabpage_get_number(home))
  local n, wins = #jobs, #api.nvim_list_wins()
  t.said = {}
  submit("gone")
  t.eq("the asking tab page is closed: nothing runs", { #jobs, #api.nvim_list_wins() }, { n, wins })
  t.eq(
    "... and a message says why",
    table.concat(t.said, "\n"):find("tab page it was asked in is closed", 1, true) ~= nil,
    true
  )
end
vim.cmd("silent! tabonly | silent! only")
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
