-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/native_preview_focus_spec.lua -- `<S-Tab>` (neo-tree's `focus_preview`) moves the cursor
-- from the native tree into the open preview: the float in float mode; with no preview open it says
-- so and the cursor stays in the tree.
--
--   nvim --clean --headless -u NONE -l TESTS/native_preview_focus_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local T = dofile(here .. "/native_drive.lua")({
  name = "native_preview_focus_spec",
  setup = { native = { watch = false } },
  features = {
    file_watcher = { enabled = false },
    opened_sync = { enabled = false }, -- needs BufModifiedSet, which the WSL neovim lacks; unrelated here
    preview = { enabled = true, mode = "float", cursor_debounce_ms = 10 },
  },
  files = { "README.md" },
})
local eq, ok, feed = T.eq, T.ok, T.feed
local adapter = T.adapter
local tree_win = adapter.get_winid()

T.on("README.md")
T.settle(80)

-- no preview yet: `<S-Tab>` says so and stays
feed("<S-Tab>")
eq("with no preview open the cursor stays in the tree", vim.api.nvim_get_current_win(), tree_win)

-- open the float with <Tab>, then focus it
feed("<Tab>")
T.settle(80)
feed("<S-Tab>")
local win = vim.api.nvim_get_current_win()
ok("<S-Tab> leaves the tree", win ~= tree_win)
eq("<S-Tab> lands in the preview float", vim.api.nvim_win_get_config(win).relative ~= "", true)

-- leaving the float ends the preview and lands back in the tree
vim.api.nvim_set_current_win(tree_win)
T.settle(80)
local open = 0
for _, w in ipairs(vim.api.nvim_list_wins()) do
  if vim.api.nvim_win_get_config(w).relative ~= "" then open = open + 1 end
end
eq("leaving the float closes it", open, 0)

T.finish()
