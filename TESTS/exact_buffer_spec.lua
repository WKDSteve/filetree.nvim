-- TESTS/exact_buffer_spec.lua -- "the buffer of this file" is that one, not one whose name contains it.
--
--   nvim --clean --headless -u NONE -l TESTS/exact_buffer_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

---Open `rel` in the editor window with an unsaved change.
local function change(rel, text)
  vim.cmd("edit " .. vim.fn.fnameescape(t.path(rel)))
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { text })
  return vim.api.nvim_get_current_buf()
end

-- ── save the buffer of the node under the cursor ──────────────────────────────

local buffer_save = require("filetree.features.fileops.buffer_save")
buffer_save.setup({ enabled = true, keymap_adjacent = false, keymap_node = false }, t.adapter)
t.put("save/notes.md", { "notes" })
t.put("save/notes.md.bak", { "old" })
local bak = change("save/notes.md.bak", "unfinished")
t.at("save/notes.md")
buffer_save.save_node()
t.eq(
  "a file that is not open: its longer-named neighbour is not written",
  t.cat("save/notes.md.bak"),
  "old"
)
t.eq("... and it is said", t.heard("File not loaded"), true)
t.at("save")
buffer_save.save_node()
t.eq("a folder: no file in it is written", t.cat("save/notes.md.bak"), "old")
t.at("save/notes.md.bak")
buffer_save.save_node()
t.eq("the file itself is", t.cat("save/notes.md.bak"), "unfinished")
vim.api.nvim_buf_delete(bak, { force = true })
-- one folder by two ways: Neovim resolves a linked folder in the name of a buffer, the tree may not
local find = require("filetree.util.buffer").find_by_path
t.put("real/f.md", { "F" })
assert(vim.uv.fs_symlink(t.path("real"), t.path("linked"), { junction = true }))
local through = vim.fn.bufadd(t.path("linked/f.md"))
vim.fn.bufload(through)
t.eq("a file opened through a linked folder", find(t.path("real/f.md")), through)
t.eq("... asked for through it", find(t.path("linked/f.md")), through)
vim.fn.delete(t.path("real/f.md"))
t.eq("... also when the file is deleted", {
  find(t.path("real/f.md")),
  find(t.path("linked/f.md")),
}, { through, through })
t.eq("a file of that name elsewhere is another one", find(t.path("save/f.md")), -1)
vim.api.nvim_buf_delete(through, { force = true })

-- one file under two spellings, where the file system folds case (Windows, most macOS volumes)
if vim.uv.fs_stat(t.path("save/NOTES.md")) then
  local other = change("save/NOTES.md", "typed")
  t.at("save/notes.md")
  buffer_save.save_node()
  t.eq("the buffer opened as NOTES.md is that of notes.md", t.cat("save/notes.md"), "typed")
  vim.api.nvim_buf_delete(other, { force = true })
end

-- ── create a file ─────────────────────────────────────────────────────────────

local name
require("ui.kit").input = function(o)
  o.on_submit(name)
end
local smart_create = require("filetree.features.fileops.smart_create")
smart_create.setup({ enabled = true, keymap = false }, t.adapter)
t.put("new/list.txt.old", { "old" })
local old = change("new/list.txt.old", "unfinished")
vim.o.hidden = true
t.at("new")
name = "list.txt"
smart_create.create()
t.eq(
  "a new file whose name an open buffer contains is created",
  t.ls("new"),
  { "list.txt", "list.txt.old" }
)
t.eq("... and that buffer keeps its change", vim.bo[old].modified, true)

t.finish("exact_buffer_spec")
