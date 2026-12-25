-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil
-- TESTS/linked_folder_reveal_spec.lua -- the own tree, rooted at a linked folder, follows the buffer: the name of a
-- buffer has its folder resolved by Neovim (not on Windows: the files are opened by their real name here), the nodes
-- keep the spelling of the root. `/tmp` and `/var` are such links on macOS. The link is a real one (a junction on
-- Windows, which needs no right), so this is red everywhere without the fix.
--
--   nvim --clean --headless -u NONE -l TESTS/linked_folder_reveal_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local T = dofile(here .. "/native_drive.lua")({
  name = "linked_folder_reveal_spec",
  setup = { native = { watch = false } },
  features = {
    file_watcher = { enabled = false },
    auto_reveal = { enabled = true, debounce_ms = 40 },
    cwd_sync = { enabled = false },
    open_replace = { enabled = true },
    no_name_guard = { enabled = false },
  },
  files = { "a.md", "b.md", "sub/c.md", "README.md" },
})
local eq, dir, adapter = T.eq, assert(vim.uv.fs_realpath(T.dir)):gsub("\\", "/"), T.adapter
local api = vim.api

local link = T.norm(vim.fn.tempname())
if not vim.uv.fs_symlink(dir, link, { dir = true, junction = true }) then
  T.na("this system lets this user make no link")
  T.finish()
  return
end

---@param rel string
local function edit(rel)
  api.nvim_set_current_win(T.editor_win)
  vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/" .. rel))
end
---@return string? path  Of the node the cursor of the tree is on, below the link.
local function at()
  local node = adapter.get_current_node()
  return node and node.path and node.path:gsub("^" .. vim.pesc(link) .. "/", "")
end

edit("a.md")
adapter.open_reveal(link .. "/a.md", 0, link)
T.settle(200)
eq("(the tree shows the folder as it was given)", adapter.get_root_path(), link)
api.nvim_set_current_win(T.editor_win)
T.settle(700) -- a tree that was just left holds its cursor for a moment, on purpose

edit("b.md")
T.settle(300)
eq("a buffer entered: the cursor of the tree is on its file", at(), "b.md")
edit("sub/c.md")
T.settle(400)
eq("... in a folder that was closed: too", at(), "sub/c.md")
eq("... and the root is spelled as before", adapter.get_root_path(), link)

-- cwd_sync reveals by itself
local cwd_sync = require("filetree.features.nav.cwd_sync")
require("filetree.features.nav.auto_reveal").setup({ enabled = false }, adapter)
vim.cmd("cd " .. vim.fn.fnameescape(link))
cwd_sync.setup({ enabled = true, change_dir = false, debounce_ms = 20 }, adapter)
edit("a.md")
T.settle(400)
eq("cwd_sync: the cursor of the tree is on the file", at(), "a.md")

-- the file under the cursor is the one in the editor window: swapping is only going there
do
  local buf = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(buf, 0, -1, false, { "unsaved" })
  api.nvim_set_current_win(adapter.get_winid())
  local from = T.mark()
  require("filetree.features.fileops.open_replace").open_swap()
  eq("open_swap on the file that is open: nothing to complain about", T.loud(from), {})
  eq("... and the cursor is in its window", api.nvim_get_current_buf(), buf)
  vim.bo[buf].modified = false
end

vim.cmd("cd " .. vim.fn.fnameescape(vim.fn.fnamemodify(here, ":h")))
vim.uv.fs_unlink(link)
T.finish()
