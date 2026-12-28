---@diagnostic disable: need-check-nil, duplicate-set-field
-- TESTS/dead_folder_switch_spec.lua -- `:q` and a window switch do not wait for a folder that does not answer (a
-- network drive that is gone); breadcrumbs and auto_reveal keep the last state and catch up later.
--
-- No network and no mount: whatever looks below the folder `dead` waits until the file `alive` appears. In the
-- threads of `util.dir_reader` they do wait; in the main thread, where that would be the freeze, each look is
-- counted instead.
--
--   nvim --clean --headless -u NONE -l TESTS/dead_folder_switch_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
local uv = vim.uv

local reader = require("filetree.util.dir_reader")
-- before the first thread starts: they take the function as it is then
reader._list = function(path)
  local raw = path:byte(1) == 1 and path:sub(2) or path
  local base = raw:gsub("\\", "/"):match("^(.*)/dead/")
  if base then
    while not vim.uv.fs_stat(base .. "/alive") do
      vim.uv.sleep(20)
    end
  end
  if path:byte(1) == 1 then return "+\0" end
  return "+\0"
end

t.put("live/a.txt", { "a" })
t.put("dead/b.txt", { "b" })
t.put("dead/c.txt", { "c" })

local revealed = {}
require("filetree").adapter = function()
  return t.adapter
end
t.adapter.get_winid = function()
  return -1
end
t.adapter.get_root_path = function()
  return t.work
end
t.adapter.get_node_line = function(path)
  revealed[#revealed + 1] = vim.fs.basename(path)
  return 1
end
t.adapter.scroll_to_line = function() end
require("filetree.features.ui.breadcrumbs").setup(
  { enabled = true, mode = "statusline" },
  t.adapter
)
require("filetree.features.nav.auto_reveal").setup(
  { enabled = true, debounce_ms = 1, only_if_open = false },
  t.adapter
)
require("filetree.util.bufevents").install()
local crumbs = require("filetree.features.ui.breadcrumbs")
local function shown()
  return (crumbs.component():match("[^ ]*$"))
end
local function settled(name)
  return vim.wait(10000, function()
    return shown() == name and revealed[#revealed] == name
  end, 5)
end

local dead, alive = t.path("dead"):lower(), false
local looked = 0
local function watch(tbl, name)
  local real = tbl[name]
  tbl[name] = function(p, ...)
    if not alive and type(p) == "string" and p:gsub("\\", "/"):lower():find(dead, 1, true) then
      looked = looked + 1
    end
    return real(p, ...)
  end
end
for _, name in ipairs({ "fs_stat", "fs_lstat", "fs_realpath", "fs_scandir", "fs_access" }) do
  watch(uv, name)
end
for _, name in ipairs({ "isdirectory", "filereadable", "getftype", "resolve", "fnamemodify" }) do
  watch(vim.fn, name)
end

-- Neovim 0.13 asks `isdirectory()` on every BufEnter to list folders itself (`nvim.dir`): its look is not ours.
pcall(vim.api.nvim_del_augroup_by_name, "nvim.dir")

vim.cmd("edit " .. vim.fn.fnameescape(t.path("live/a.txt")))
t.eq("a folder that answers: the handlers run at once", shown(), "a.txt")
t.eq("... and the file is revealed", settled("a.txt"), true)

local function timed(fn)
  local started = uv.hrtime()
  fn()
  return (uv.hrtime() - started) / 1e6
end

local first = timed(function()
  vim.cmd("vsplit " .. vim.fn.fnameescape(t.path("dead/b.txt")))
end)
t.eq("entering a file of a dead folder is over within a few seconds", first < 5000, true)
looked = 0 -- the command itself opens the file: what counts is what happens on entering it again
local to_live = timed(function()
  vim.cmd("wincmd p")
end)
local back = timed(function()
  vim.cmd("wincmd p")
end)
t.eq("a switch away and back does not wait again", to_live + back < 2000, true)
t.eq("... and nothing looks below the folder in the main thread", looked, 0)
t.eq("breadcrumbs keep the last state", shown(), "a.txt")
t.eq("... and so does the reveal", revealed[#revealed], "a.txt")
vim.cmd("topleft 20vsplit")
local tree_win = vim.api.nvim_get_current_win()
vim.cmd("wincmd p") -- back to the dead file
local tree = vim.api.nvim_create_buf(false, true)
vim.bo[tree].filetype = "fake-tree"
vim.api.nvim_win_set_buf(tree_win, tree)
t.adapter.get_winid = function()
  return tree_win
end
looked = 0
local into_tree = timed(function()
  vim.api.nvim_set_current_win(tree_win)
end)
t.eq("stepping into the tree does not wait either", into_tree < 2000, true)
t.eq("... and does not look at the file of the dead folder", looked, 0)
vim.cmd("quit")
t.adapter.get_winid = function()
  return -1
end

local quit = timed(function()
  vim.cmd("quit")
end)
t.eq(":q of its window does not wait", quit < 2000, true)
t.eq("... the window is closed", #vim.api.nvim_tabpage_list_wins(0), 1)

vim.wait(700) -- auto_reveal holds still for a moment after the tree was entered
vim.cmd("edit " .. vim.fn.fnameescape(t.path("dead/c.txt")))
alive = true
vim.fn.writefile({}, t.path("alive"))
t.eq("once the folder answers, the newest file is caught up on", settled("c.txt"), true)
t.eq("the file left meanwhile is not", vim.tbl_contains(revealed, "b.txt"), false)

local done = 0
reader.touch(t.path("live"), function()
  done = done + 1
end)
t.eq("touch never answers before it returns", done, 0)
t.eq(
  "... and answers",
  vim.wait(5000, function()
    return done == 1
  end, 1),
  true
)

t.finish("dead_folder_switch_spec")
