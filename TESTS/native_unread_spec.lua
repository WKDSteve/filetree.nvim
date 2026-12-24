-- TESTS/native_unread_spec.lua -- the own tree when something does not work out: a folder that cannot
-- be read any more, a tree in an editor window that stays on screen, one reader of several that raises.
--
--   nvim --clean --headless -u NONE -l TESTS/native_unread_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
vim.o.columns, vim.o.lines = 120, 40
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

t.finish("native_unread_spec")
