---@diagnostic disable: need-check-nil, undefined-field
-- breadcrumbs_windows_spec.lua -- the trail in the winbar with more than one window, on the own tree: entering a file
-- leaves the other windows with theirs, the cursor in the tree names its node in all of them, and back in a file each
-- window names its own again. A window without a file (a terminal, a scratch buffer) keeps no trail.
--
-- Usage: nvim --clean --headless -u NONE -l TESTS/breadcrumbs_windows_spec.lua

local here = vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, "S").source:sub(2)))
local F = dofile(here .. "/top_level_fixture.lua")
local t = F.t

local work = vim.fn.tempname()
for _, rel in ipairs({ ".git/HEAD", "src/one.txt", "src/two.txt", "three.txt" }) do
  vim.fn.mkdir(vim.fs.dirname(work .. "/" .. rel), "p")
  vim.fn.writefile({ rel }, work .. "/" .. rel)
end
work = vim.fs.normalize(assert(vim.uv.fs_realpath(work)), { expand_env = false })
vim.api.nvim_set_current_dir(work)

vim.cmd.edit("src/one.txt")
require("filetree").setup({
  adapter = "native",
  deps_popup = false,
  features = {
    breadcrumbs = { enabled = true, mode = "winbar", separator = "/" },
    session = { enabled = false },
    close_on_open = { enabled = false },
    auto_reveal = { enabled = false },
  },
})
local adapter = require("filetree").adapter()
local first = vim.api.nvim_get_current_win()
adapter.open_cwd()
local tree = adapter.get_winid()

---The trail a window shows, without its highlights ("" without one).
---@param win integer
---@return string
local function trail(win)
  local bar = vim.wo[win].winbar
  if bar == "" then return "" end
  return vim.trim(vim.api.nvim_eval_statusline(bar, { winid = win, use_winbar = true }).str)
end

---Wait for the trails (they are written through vim.schedule) and compare them.
---@param name string
---@param want table<integer, string>
local function shows(name, want)
  local got
  vim.wait(3000, function()
    got = {}
    for win in pairs(want) do
      got[win] = trail(win)
    end
    return vim.deep_equal(got, want)
  end, 10)
  t.eq(name, got, want)
end

vim.api.nvim_set_current_win(first)
vim.cmd.vsplit("src/two.txt")
local second = vim.api.nvim_get_current_win()
shows("entering a file: each window names its own", {
  [first] = "src/one.txt",
  [second] = "src/two.txt",
})

vim.api.nvim_set_current_win(first)
vim.cmd.edit("three.txt")
shows("another file in the first window: the second keeps its own", {
  [first] = "three.txt",
  [second] = "src/two.txt",
})

vim.api.nvim_set_current_win(tree)
vim.api.nvim_win_set_cursor(tree, { assert(adapter.get_node_line(work .. "/src")), 0 })
vim.api.nvim_exec_autocmds("CursorMoved", { buffer = vim.api.nvim_win_get_buf(tree) })
shows("the cursor in the tree: its node in every window", { [first] = "src", [second] = "src" })

vim.api.nvim_set_current_win(second)
vim.cmd("belowright new")
vim.bo.buftype = "nofile"
local scratch = vim.api.nvim_get_current_win()
vim.api.nvim_set_current_win(tree)
vim.api.nvim_exec_autocmds("CursorMoved", { buffer = vim.api.nvim_win_get_buf(tree) })
shows("... a window without a file too", { [scratch] = "src" })

vim.api.nvim_set_current_win(second)
shows("back in a file: every window names its own, the one without a file none", {
  [first] = "three.txt",
  [second] = "src/two.txt",
  [scratch] = "",
})

t.finish("breadcrumbs_windows_spec")
