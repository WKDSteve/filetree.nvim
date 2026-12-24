-- TESTS/editor_window_spec.lua -- a file opened from the tree goes to an editor window of this tab.
--
--   nvim --clean --headless -u NONE -l TESTS/editor_window_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local T = dofile(here .. "/native_drive.lua")({
  name = "editor_window_spec",
  setup = { native = { watch = false } },
  features = {
    file_watcher = { enabled = false },
    find_files = { enabled = true, prefer = "builtin", reveal_on_open = false },
  },
  files = { "README.md", "src/a.lua" },
})
local eq, dir = T.eq, T.dir
local api = vim.api
local adapter = T.adapter

---The file in the current window, relative to the project.
local function shown()
  return T.norm(api.nvim_buf_get_name(0)):sub(#dir + 2)
end

api.nvim_set_current_win(adapter.get_winid())
T.on("src")
T.answer("select", 1)
local ran, err = pcall(require("filetree.features.search.find_files").find)
T.settle(300)
eq("find files from the tree: no error", ran or err, true)
eq("... the file is open", shown(), "src/a.lua")
eq(
  "... beside the tree",
  adapter.is_open() and api.nvim_get_current_win() ~= adapter.get_winid(),
  true
)

-- a second tab with nothing but a tree in it; the first tab has an editor window
local tab1 = api.nvim_get_current_tabpage()
vim.cmd("tabnew")
local tab2 = api.nvim_get_current_tabpage()
adapter.toggle_at("left", { dir = dir })
T.settle(50)
api.nvim_set_current_win(adapter.get_winid())
vim.cmd("only")
T.on("src")
T.answer("select", 1)
require("filetree.features.search.find_files").find()
T.settle(300)
eq("the file opens in the tab one is in", api.nvim_get_current_tabpage(), tab2)
eq("... not in the first one", api.nvim_get_current_tabpage() ~= tab1 and shown(), "src/a.lua")

T.finish()
