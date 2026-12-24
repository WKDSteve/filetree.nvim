-- TESTS/refs_moved_file_spec.lua -- a reference in a file that is moved in the same step as its target.
--
--   nvim --clean --headless -u NONE -l TESTS/refs_moved_file_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
local refs = require("filetree.refs")
-- no ripgrep and no git: the walk finds the same files without starting a program
local real_executable = vim.fn.executable
vim.fn.executable = function(name)
  if name == "rg" or name == "git" then return 0 end
  return real_executable(name)
end
vim.cmd.cd(vim.fn.fnameescape(t.work))
local rename_batch = require("filetree.features.fileops.rename_batch")
rename_batch.setup({ enabled = true, use_safety = false, keymap = false }, t.adapter)

---Rename the nodes `rels` to `names`, wait for the references.
local function rename(rels, names)
  t.nodes = vim.tbl_map(t.node_of, rels)
  rename_batch.open()
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(buf, 2, -1, false, names)
  vim.cmd("silent write")
  vim.wait(10000, function()
    return not vim.api.nvim_buf_is_valid(buf)
  end, 10)
end

for _, own in ipairs({ false, true }) do
  local with = own and " (outgoing_links on)" or ""
  refs.setup({
    on_rename = "auto",
    scan = { root = "cwd" },
    outgoing_links = { enabled = own },
  })
  vim.fn.delete(t.path("w"), "rf")
  t.put("w/a.md", { "see [b](b.md) and [c](./c.md)" })
  t.put("w/b.md", { "back to [a](a.md)" })
  t.put("w/c.md", { "" })
  rename({ "w/a.md", "w/b.md" }, { "a2.md", "b2.md" })
  t.eq("both renamed: the link follows" .. with, t.cat("w/a2.md"), "see [b](b2.md) and [c](./c.md)")
  t.eq("... in both directions" .. with, t.cat("w/b2.md"), "back to [a](a2.md)")

  t.put("i.md", { "[x](d/x.md) [z](d/z.md)" })
  t.put("d/x.md", { "[z](z.md)" })
  t.put("d/z.md", { "" })
  rename({ "d", "d/x.md" }, { "e", "y.md" })
  t.eq(
    "a folder and a file in it: links from outside" .. with,
    t.cat("i.md"),
    "[x](e/y.md) [z](e/z.md)"
  )
  t.eq("... and inside stay right" .. with, t.cat("e/y.md"), "[z](z.md)")
  vim.fn.delete(t.path("e"), "rf")
end

vim.fn.executable = real_executable
vim.cmd.cd("/")
t.finish("refs_moved_file_spec")
