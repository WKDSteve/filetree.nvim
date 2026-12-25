-- TESTS/linked_folder_spec.lua -- the tree is rooted at a linked folder, the buffers carry the name behind the link.
-- Neovim resolves the folder in the name of a buffer (not on Windows: there the file is opened by its real name here),
-- the nodes keep the spelling of the root: `/tmp` and `/var` are such links on macOS, a project folder anywhere.
-- The link is a real one (a junction on Windows, which needs no right), so this is red everywhere without the fix.
--
--   nvim --clean --headless -u NONE -l TESTS/linked_folder_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
local api = vim.api
vim.o.swapfile = false
vim.o.hidden = true

---@param rel string  Through the real folder.
---@return integer bufnr
local function open(rel)
  vim.cmd("edit " .. vim.fn.fnameescape(t.path(rel)))
  return api.nvim_get_current_buf()
end
---@return string
local function name(bufnr)
  return (api.nvim_buf_get_name(bufnr):gsub("\\", "/"))
end

t.put("real/a.md", { "a" })
if not vim.uv.fs_symlink(t.path("real"), t.path("link"), { dir = true, junction = true }) then
  print("  n/a  this system lets this user make no link")
  t.finish("linked_folder_spec")
end
local buffer = require("filetree.util.buffer")

-- ── a file or folder renamed in the tree takes its buffers along ──────────────
do
  t.put("real/old.md", { "old" })
  local buf = open("real/old.md")
  vim.fn.rename(t.path("real/old.md"), t.path("real/new.md"))
  t.eq(
    "rename: the buffer is found",
    buffer.relocate(t.path("link/old.md"), t.path("link/new.md")),
    1
  )
  t.eq("... and has the new name", vim.fs.basename(name(buf)), "new.md")

  t.put("real/dir/sub/x.md", { "x" })
  buf = open("real/dir/sub/x.md")
  vim.fn.rename(t.path("real/dir"), t.path("real/dir2"))
  t.eq("a folder: too", buffer.relocate(t.path("link/dir"), t.path("link/dir2")), 1)
  t.eq("... below its new name", name(buf):match("/dir2/sub/x%.md$"), "/dir2/sub/x.md")
  buf = open("real/a.md")
  t.eq("a longer name is another file", buffer.relocate(t.path("link/a"), t.path("link/b")), 0)
  t.eq("... and left alone", vim.fs.basename(name(buf)), "a.md")
end

-- ── what is deleted in the tree closes its buffers, and only those ────────────
do
  t.put("real/gone.md", { "gone" })
  local buf = open("real/gone.md")
  open("real/a.md")
  vim.fn.delete(t.path("real/gone.md"))
  t.eq("delete: the buffer is closed", buffer.close_for_path(t.path("link/gone.md")), 1)
  t.eq("... it is gone", api.nvim_buf_is_valid(buf) and api.nvim_buf_is_loaded(buf), false)

  t.put("real/box/in.md", { "in" })
  open("real/box/in.md")
  open("real/a.md")
  vim.fn.delete(t.path("real/box"), "rf")
  t.eq("a folder: so are the buffers below it", buffer.close_for_path(t.path("link/box")), 1)

  -- the deleted entry is a link itself: what it led to is still there, and so are its buffers
  t.put("real/keep/k.md", { "k" })
  assert(
    vim.uv.fs_symlink(t.path("real/keep"), t.path("real/way"), { dir = true, junction = true })
  )
  local kept = open("real/keep/k.md")
  api.nvim_buf_set_lines(kept, 0, -1, false, { "unsaved" })
  t.eq("a link to a folder, still there: nothing", buffer.close_for_path(t.path("link/way")), 0)
  vim.uv.fs_unlink(t.path("real/way"))
  t.eq("... deleted: nothing", buffer.close_for_path(t.path("link/way")), 0)
  if vim.uv.fs_symlink(t.path("real/keep/k.md"), t.path("real/k-link.md")) then
    t.eq(
      "a link to a file, still there: nothing",
      buffer.close_for_path(t.path("link/k-link.md")),
      0
    )
    vim.uv.fs_unlink(t.path("real/k-link.md"))
    t.eq("... deleted: nothing", buffer.close_for_path(t.path("link/k-link.md")), 0)
  else
    print("  n/a  a link to a file: this system lets this user make none")
  end
  t.eq("the unsaved text is still there", api.nvim_buf_get_lines(kept, 0, -1, false), { "unsaved" })
  -- a name of its own in another folder
  t.put("other/k.md", { "k" })
  t.eq("the same name elsewhere: nothing", buffer.close_for_path(t.path("other/k.md")), 0)
  vim.bo[kept].modified = false
end

-- ── what is shown: a file below the linked folder is named relative to it ──────
do
  local path = require("filetree.util.path")
  t.eq(
    "relative: below the linked folder",
    path.relative(t.path("real/s/x.md"), t.path("link")),
    "s/x.md"
  )
  t.eq(
    "... and the other way round",
    path.relative(t.path("link/s/x.md"), t.path("real")),
    "s/x.md"
  )
  t.eq(
    "a neighbour is not below it",
    path.in_root(t.path("real2/x.md"), t.path("link")),
    t.path("real2/x.md")
  )
  -- the entry itself is not followed: a link in the folder is shown as the link
  if vim.uv.fs_symlink(t.path("other/k.md"), t.path("real/out.md")) then
    t.eq(
      "a link in it is shown as itself",
      path.relative(t.path("real/out.md"), t.path("link")),
      "out.md"
    )
  end

  local buf = open("real/s/x.md")
  local labels = {}
  for _, node in ipairs(require("filetree.native.source.buffers").nodes(t.path("link"))) do
    labels[node.data.bufnr] = node.label
  end
  t.eq("the list of buffers: too", labels[buf], "s/x.md")

  local folders = {}
  for _, at in ipairs({ "real/s/x.md", "real/x.md" }) do
    local tree = require("filetree.native.source.diagnostics").tree({
      { path = t.path(at), lnum = 0, col = 0, severity = "error", message = "m" },
    }, t.path("link"))
    folders[#folders + 1] = tree[1].label
  end
  t.eq("the list of diagnostics: too", folders, { "s", "." })
end

-- ── a share is not looked at ──────────────────────────────────────────────────
do
  local realpath, asked = vim.uv.fs_realpath, {}
  local share = api.nvim_create_buf(true, false)
  local get_name = api.nvim_buf_get_name
  ---@diagnostic disable: duplicate-set-field
  api.nvim_buf_get_name = function(b)
    return b == share and "//server/share/dir/f.md" or get_name(b)
  end
  vim.uv.fs_realpath = function(p, ...)
    asked[#asked + 1] = p
    return realpath(p, ...)
  end
  buffer.close_for_path(t.path("link/nothing.md"))
  buffer.relocate("//server/other/dir", "//server/other/dir2")
  require("filetree.util.path").in_root("//server/share/dir/f.md", t.path("link"))
  require("filetree.util.path").in_root(t.path("real/a.md"), "//server/share")
  vim.uv.fs_realpath, api.nvim_buf_get_name = realpath, get_name
  ---@diagnostic enable: duplicate-set-field
  local on_share = vim.tbl_filter(function(p)
    return p:gsub("\\", "/"):sub(1, 2) == "//"
  end, asked)
  t.eq("a share is not resolved", on_share, {})
  api.nvim_buf_delete(share, { force = true })
end

t.finish("linked_folder_spec")
