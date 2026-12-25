-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil
-- TESTS/linked_folder_refs_spec.lua -- references in a file with unsaved changes, with the tree rooted at a linked
-- folder: the name of the buffer has its folder resolved by Neovim (not on Windows: the file is opened by its real
-- name here), the search and the rename use the spelling of the tree. Each case runs through the real folder as well:
-- the answer has to be the same. The link is a real one (a junction on Windows, which needs no right).
--
--   nvim --clean --headless -u NONE -l TESTS/linked_folder_refs_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
local api = vim.api
vim.o.hidden = true
vim.o.swapfile = false

local refs = require("filetree.refs")
local scan = require("filetree.refs.scan")
refs.setup({ providers = { markdown = true }, outgoing_links = { mode = "off" } })

t.put("real/.git/HEAD", { "ref: refs/heads/main" })
if not vim.uv.fs_symlink(t.path("real"), t.path("link"), { dir = true, junction = true }) then
  print("  n/a  this system lets this user make no link")
  t.finish("linked_folder_refs_spec")
end

---@param cond fun(): boolean?
local function soon(cond)
  return (vim.wait(20000, cond, 5))
end
---A file opened by its real name, with `lines` typed and not saved.
---@param rel string
---@param lines string[]
---@return integer
local function typed(rel, lines)
  vim.cmd("edit " .. vim.fn.fnameescape(t.path(rel)))
  api.nvim_buf_set_lines(0, 0, -1, false, lines)
  return api.nvim_get_current_buf()
end
---@param buf integer
---@return string[]
local function text(buf)
  return api.nvim_buf_get_lines(buf, 0, -1, false)
end

-- ── a rename that rewrites a reference in a file with unsaved changes ─────────
for _, way in ipairs({ "real", "link" }) do
  t.put("real/ren/pic.md", { "x" })
  t.put("real/ren/note.md", { "first", "[p](pic.md)" })
  local buf = typed("real/ren/note.md", { "first, typed", "[p](pic.md)" })
  local old, new = t.path(way .. "/ren/pic.md"), t.path(way .. "/ren/shot.md")
  local handle = refs.prefetch({ old }, { op = "rename", mode = "auto" })
  local applied
  handle.await(function(result)
    vim.fn.rename(old, new)
    refs.handle_result(result, { [old] = new }, { op = "rename", mode = "auto" }, function(n)
      applied = n
    end)
  end)
  soon(function()
    return applied ~= nil
  end)
  t.eq(way .. ": the reference is rewritten", applied, 1)
  t.eq("... in the buffer, what was typed is kept", text(buf), { "first, typed", "[p](shot.md)" })
  t.eq("... which is still unsaved", vim.bo[buf].modified, true)
  t.eq("... and the file is not written behind it", t.cat("real/ren/note.md"), "first|[p](pic.md)")
  refs.undo()
  t.eq("... undone in the buffer", text(buf), { "first, typed", "[p](pic.md)" })
  t.eq("... and not in the file", t.cat("real/ren/note.md"), "first|[p](pic.md)")
  api.nvim_buf_delete(buf, { force = true })
  vim.fn.delete(t.path("real/ren"), "rf")
end

-- a file that is a link itself is another entry than the file it leads to
do
  t.put("real/own/note.md", { "saved" })
  if vim.uv.fs_symlink(t.path("real/own/note.md"), t.path("real/own/alias.md")) then
    local buf = typed("real/own/note.md", { "typed" })
    t.eq("the buffer of a file, through the link", scan.buffer_for(t.path("link/own/note.md")), buf)
    t.eq("... not for a link to it", scan.buffer_for(t.path("link/own/alias.md")), nil)
    api.nvim_buf_delete(buf, { force = true })
  else
    print("  n/a  a link to a file: this system lets this user make none")
  end
  vim.fn.delete(t.path("real/own"), "rf")
end

t.finish("linked_folder_refs_spec")
