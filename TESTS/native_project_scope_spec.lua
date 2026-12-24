-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/native_project_scope_spec.lua -- the project of the tree is its root: a file outside it, opened
-- by the person, does not re-root the tree (auto_reveal), and is not what a stray [No Name] window next
-- to the tree is filled with (no_name_guard). `follow_root = true` and `:Filetree reveal` still re-root.
--
--   nvim --clean --headless -u NONE -l TESTS/native_project_scope_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local T = dofile(here .. "/native_drive.lua")({
  name = "native_project_scope_spec",
  setup = { native = { watch = false } },
  features = {
    file_watcher = { enabled = false },
    auto_reveal = { enabled = true, debounce_ms = 20 },
    no_name_guard = { enabled = true },
  },
  files = { "site/index.md", "site/about.md", "README.md" },
})
local eq, ok, dir = T.eq, T.ok, T.dir
local api = vim.api
local native = require("filetree.native")
local auto_reveal = require("filetree.features.nav.auto_reveal")

-- a second project next to the first
local blog = dir .. "_blog"
vim.fn.mkdir(blog .. "/posts", "p")
vim.fn.writefile({ "# Post" }, blog .. "/posts/post.md")

---Show the file `path` in the editor window, as if opened there.
local function open(path)
  api.nvim_set_current_win(T.editor_win)
  local buf = vim.fn.bufadd(path)
  vim.bo[buf].buflisted = true
  api.nvim_set_current_buf(buf)
end
local function name_in(win)
  return T.norm(api.nvim_buf_get_name(api.nvim_win_get_buf(win)))
end
---An empty buffer in the editor window; what the window shows once the guard had its turn.
local function stray()
  api.nvim_set_current_win(T.editor_win)
  vim.cmd("enew")
  T.settle(150)
  return name_in(T.editor_win)
end

T.tree()
local view = native.current()
eq("(the tree shows the first project)", view.root, dir)
api.nvim_set_current_win(T.editor_win)
T.settle(700) -- the pause after the tree was entered is over

-- ── auto_reveal ───────────────────────────────────────────────────────────────
open(dir .. "/site/index.md")
ok(
  "a file of the project is revealed",
  T.wait(function()
    return (T.adapter.get_current_node() or {}).path == dir .. "/site/index.md"
  end)
)
open(blog .. "/posts/post.md")
T.settle(400)
eq("a file of another project does not re-root the tree", view.root, dir)
eq("... and leaves its cursor alone", T.adapter.get_current_node().path, dir .. "/site/index.md")
api.nvim_set_current_win(view.win)
T.settle(400)
eq("entering the tree from it does not re-root it either", view.root, dir)
api.nvim_set_current_win(T.editor_win)
T.settle(700)

-- ── no_name_guard ─────────────────────────────────────────────────────────────
-- the alternate file is the one of the other project
open(dir .. "/site/about.md")
open(blog .. "/posts/post.md")
local shown = stray()
ok("an empty window gets a file of the project, not the alternate of another", T.wait(function()
  return vim.startswith(name_in(T.editor_win), dir .. "/")
end) and vim.startswith(shown, dir .. "/"))

open(blog .. "/posts/post.md")
for _, buf in ipairs(api.nvim_list_bufs()) do
  if vim.startswith(T.norm(api.nvim_buf_get_name(buf)), dir .. "/") then
    api.nvim_buf_delete(buf, { force = true })
  end
end
eq("only files of another project open: the window stays empty", stray(), "")

T.adapter.close()
T.settle(50)
eq("(the tree is closed)", T.adapter.get_winid(), nil)
eq("without a tree any real file will do", stray(), T.norm(blog .. "/posts/post.md"))

-- ── asked for ─────────────────────────────────────────────────────────────────
T.tree()
view = native.current()
if view.root ~= dir then T.adapter.set_root(dir) end
T.settle(100)
eq("(the tree shows the first project again)", view.root, dir)
open(blog .. "/posts/post.md")
T.settle(700)
eq("(still, with the other file open)", view.root, dir)
auto_reveal.reveal_current()
ok(
  "reveal_current (:Filetree reveal) re-roots for it",
  T.wait(function()
    return view.root ~= dir
  end)
)

T.adapter.set_root(dir)
auto_reveal.teardown()
auto_reveal.setup({ enabled = true, debounce_ms = 20, follow_root = true }, T.adapter)
open(dir .. "/README.md")
T.settle(100)
eq("(back on the first project)", view.root, dir)
open(blog .. "/posts/post.md")
ok(
  "follow_root = true: the tree follows into the other project",
  T.wait(function()
    return view.root ~= dir
  end)
)

-- ── a linked folder of the tree ───────────────────────────────────────────────
local path = require("filetree.util.path")
eq("the root itself is under the root", path.is_under(dir, dir), true)
eq("a sibling whose name begins alike is not", path.is_under(blog .. "/posts/post.md", dir), false)
if vim.fn.has("win32") == 0 then
  assert(vim.uv.fs_symlink(blog, dir .. "/linked"))
  eq("a file in a linked folder is", path.is_under(dir .. "/linked/posts/post.md", dir), true)
  assert(vim.uv.fs_symlink(dir, dir .. "_link"))
  eq("a file through a link to the root is", path.is_under(dir .. "_link/README.md", dir), true)
  vim.fn.delete(dir .. "_link")
  vim.fn.delete(dir .. "/linked")
end

vim.fn.delete(blog, "rf")
eq("nothing at warning level in the whole run", T.loud(), {})
T.finish()
