-- TESTS/buffer_save_update_spec.lua -- `force = false`: "Saved" only when something was written.
--
--   nvim --clean --headless -u NONE -l TESTS/buffer_save_update_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
dofile(here .. "/fake_clipboard.lua")
local t = dofile(here .. "/fake_tree.lua")

local buffer_save = require("filetree.features.fileops.buffer_save")
buffer_save.setup(
  { enabled = true, force = false, keymap_adjacent = false, keymap_node = false },
  t.adapter
)

t.put("a.txt", { "on disk" })
vim.cmd("edit " .. vim.fn.fnameescape(t.path("a.txt")))
t.at("a.txt")

t.said = {}
buffer_save.save_node()
t.eq("unchanged: nothing is said to be saved", t.heard("Saved:"), false)
t.eq("... it says there was nothing to save", t.heard("No changes to save"), true)

vim.api.nvim_buf_set_lines(0, 0, -1, false, { "typed" })
t.said = {}
buffer_save.save_node()
t.eq("changed: it is written", t.cat("a.txt"), "typed")
t.eq("... and said", t.heard("Saved:"), true)

t.finish("buffer_save_update_spec")
