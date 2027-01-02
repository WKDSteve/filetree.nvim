-- TESTS/native_unread_spec.lua -- the own tree when something does not work out: a folder that cannot
-- be read any more, a tree in an editor window that stays on screen, one reader of several that raises.
--
--   nvim --clean --headless -u NONE -l TESTS/native_unread_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
require("filetree").setup({ adapter = "native" })
local native = require("filetree.native")
local list = require("filetree.native.fs.list")

t.put("n/a.txt", { "A" })
t.put("n/b.txt", { "B" })
t.put("n/dir/x", { "X" })
local root = list.norm(t.path("n"))

-- ── a file opened in a split beside a tree that sits in an editor window ──────

local view = native.ensure(root)
view:open("current")
local win = vim.api.nvim_get_current_win()
view:set_cursor(view:line_of(root .. "/a.txt"))
t.eq("the file opens in a split", native.open_path(view, root .. "/a.txt", "split"), true)
vim.api.nvim_set_current_win(win)
vim.api.nvim_win_set_cursor(win, { view:line_of(root .. "/b.txt"), 0 })
t.eq("the tree beside it is still open", view:is_open(), true)
t.eq("... and answers with the row under its cursor", view:current().id, root .. "/b.txt")

-- ── a folder without permission ───────────────────────────────────────────────

if vim.fn.has("win32") == 0 and vim.uv.getuid() ~= 0 then
  view:expand(root .. "/dir")
  t.eq("the folder shows its file", view:line_of(root .. "/dir/x") ~= nil, true)
  assert(vim.uv.fs_chmod(t.path("n/dir"), 0))
  view:refresh()
  t.eq("without permission it stays in the tree", view:line_of(root .. "/dir") ~= nil, true)
  t.eq("... as an empty folder", view:line_of(root .. "/dir/x"), nil)
  view:refresh_dir(root .. "/dir")
  vim.wait(1000, function()
    return #list.reading() == 0
  end, 5)
  t.eq("... also when it is read in the background", view:line_of(root .. "/dir") ~= nil, true)
  assert(vim.uv.fs_chmod(t.path("n/dir"), 448))
  view:refresh()
  t.eq("with it again its file is back", view:line_of(root .. "/dir/x") ~= nil, true)
end
vim.fn.delete(t.path("n/dir"), "rf")
view:refresh()
t.eq("a folder that was deleted goes", view:line_of(root .. "/dir"), nil)

-- ── the root itself, gone and back ────────────────────────────────────────────

t.put("r/a.txt", { "A" })
t.put("r/dir/x", { "X" })
local gone = list.norm(t.path("r"))
view:set_root(gone)
view:expand(gone .. "/dir")
assert(vim.uv.fs_rename(t.path("r"), t.path("r2")))
require("filetree.native.action").run(view, "refresh")
t.eq("a root that is gone shows no entries any more", view:line_of(gone .. "/a.txt"), nil)
t.eq("... and it is said", t.heard("gone: " .. gone), true)
assert(vim.uv.fs_rename(t.path("r2"), t.path("r")))
t.put("r/new.txt", { "N" })
view:refresh()
t.eq("once it is back its entries are", view:line_of(gone .. "/a.txt") ~= nil, true)
t.eq("... the new ones too", view:line_of(gone .. "/new.txt") ~= nil, true)
t.put("r/later.txt", { "L" })
view:refresh()
t.eq("... and it is read again from then on", view:line_of(gone .. "/later.txt") ~= nil, true)
view:set_root(root)

-- ── several readers of one folder ─────────────────────────────────────────────

list.invalidate()
local answered = false
list.list(root, function()
  error("first reader")
end)
list.list(root, function(entries)
  answered = entries ~= nil
end)
vim.wait(1000, function()
  return answered
end, 5)
t.eq("a reader that raises does not cost the next one its answer", answered, true)
t.eq("... and its error is said", t.heard("first reader"), true)

t.finish("native_unread_spec")
