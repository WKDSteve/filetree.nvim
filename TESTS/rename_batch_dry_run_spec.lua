-- TESTS/rename_batch_dry_run_spec.lua -- a dry run keeps the buffer with the typed names.
--
--   nvim --clean --headless -u NONE -l TESTS/rename_batch_dry_run_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
dofile(here .. "/fake_clipboard.lua")
local t = dofile(here .. "/fake_tree.lua")
require("filetree.refs").setup({ enabled = false })
local rename_batch = require("filetree.features.fileops.rename_batch")
rename_batch.setup(
  { enabled = true, use_safety = false, keymap = false, dry_run = true },
  t.adapter
)

t.put("d/one", { "1" })
t.nodes = { t.node_of("d/one") }
rename_batch.open()
local buf = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_lines(buf, 2, -1, false, { "uno" })
vim.cmd("silent! write")

t.eq("the plan is shown", t.heard("dry-run"), true)
t.eq("nothing is renamed", t.ls("d"), { "one" })
local alive = vim.api.nvim_buf_is_valid(buf)
t.eq("the buffer is still there", alive, true)
t.eq(
  "... with the typed name",
  alive and vim.api.nvim_buf_get_lines(buf, 2, -1, false) or nil,
  { "uno" }
)

-- switched off, the same buffer applies
rename_batch.toggle_dry_run()
if alive then
  vim.api.nvim_set_current_buf(buf)
  vim.cmd("silent write")
end
t.eq("after the dry run the names can be applied", t.ls("d"), { "uno" })

t.finish("rename_batch_dry_run_spec")
