-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/native_preview_focus_buffer_spec.lua -- `<S-Tab>` (neo-tree's `focus_preview`) in buffer mode: the
-- cursor moves into the editor window that shows the previewed file, and that leave of the tree does not
-- end the preview (the `_focusing` guard of `preview.focus`). The float case is native_preview_focus_spec.lua.
--
--   nvim --clean --headless -u NONE -l TESTS/native_preview_focus_buffer_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local T = dofile(here .. "/native_drive.lua")({
  name = "native_preview_focus_buffer_spec",
  setup = { native = { watch = false } },
  features = {
    file_watcher = { enabled = false },
    opened_sync = { enabled = false }, -- needs BufModifiedSet, which the WSL neovim lacks; unrelated here
    preview = { enabled = true, mode = "buffer", cursor_debounce_ms = 10 },
  },
  files = { "README.md" },
})
local eq, ok, feed = T.eq, T.ok, T.feed
local adapter = T.adapter
local tree_win = adapter.get_winid()
local preview = require("filetree.features.ui.preview")

T.on("README.md")
T.settle(80)

-- open the preview in the editor window with <Tab>, then focus it
feed("<Tab>")
T.settle(80)
local editor = require("filetree.util.buffer").find_editor_win(tree_win)
local shown = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(editor)), ":t")
eq("<Tab> shows the file in the editor window", shown, "README.md")

feed("<S-Tab>")
T.settle(80)
local win = vim.api.nvim_get_current_win()
ok("<S-Tab> leaves the tree", win ~= tree_win)
eq("<S-Tab> lands in the editor window (no float)", vim.api.nvim_win_get_config(win).relative, "")
eq(
  "the editor window shows the previewed file",
  vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ":t"),
  "README.md"
)
eq("the preview is still active after the leave", preview.focus(), true)
eq("focusing again keeps the cursor in the editor window", vim.api.nvim_get_current_win(), win)

T.finish()
