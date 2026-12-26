-- TESTS/cwd_sync_tabs_spec.lua -- the cwd follows the file of the tab one is in, not one just left.
--
--   nvim --clean --headless -u NONE -l TESTS/cwd_sync_tabs_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local T = dofile(here .. "/native_drive.lua")({
  name = "cwd_sync_tabs_spec",
  setup = { native = { watch = false } },
  features = {
    file_watcher = { enabled = false },
    auto_reveal = { enabled = false },
    no_name_guard = { enabled = false }, -- it would put a file in the window without one
    -- long, so that a slow runner switches the tab before the reveal runs
    cwd_sync = { enabled = true, debounce_ms = 1500 },
  },
  files = { "README.md" },
})
local eq, dir = T.eq, T.dir
local api = vim.api
local native = require("filetree.native")
vim.fn.mkdir(dir .. "/.git", "p")
local other = dir .. "_other"
vim.fn.mkdir(other .. "/.git", "p")
vim.fn.writefile({ "x" }, other .. "/x.md")

-- tab 2: a tree on the first project, and a window without a file
local tab1 = api.nvim_get_current_tabpage()
vim.cmd("tabnew")
local tab2 = api.nvim_get_current_tabpage()
local view = native.ensure(dir)
view:open("left", false)
api.nvim_set_current_tabpage(tab1)
vim.cmd("wincmd p")
T.settle(2100) -- the pause after a visit of the tree window

vim.cmd("edit " .. vim.fn.fnameescape(other .. "/x.md"))
T.settle(50) -- the entry is seen, its reveal still waits
api.nvim_set_current_tabpage(tab2)
T.settle(2000)
eq("the tree of the tab one went to keeps its root", view.root, dir)
eq("... and the cwd stays", T.norm(vim.fn.getcwd()), dir)
api.nvim_set_current_tabpage(tab1)
T.settle(2000)
eq("back in the tab of the file the cwd follows it", T.norm(vim.fn.getcwd()), T.norm(other))

vim.cmd.cd(vim.fn.fnameescape(dir))
vim.fn.delete(other, "rf")
T.finish()
