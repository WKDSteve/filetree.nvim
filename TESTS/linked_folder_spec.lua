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
  buffer.relocate(t.path("link/nothing.md"), t.path("link/nothing2.md"))
  buffer.relocate("//server/other/dir", "//server/other/dir2")
  vim.uv.fs_realpath, api.nvim_buf_get_name = realpath, get_name
  ---@diagnostic enable: duplicate-set-field
  local on_share = vim.tbl_filter(function(p)
    return p:gsub("\\", "/"):sub(1, 2) == "//"
  end, asked)
  t.eq("a share is not resolved", on_share, {})
  api.nvim_buf_delete(share, { force = true })
end

t.finish("linked_folder_spec")
