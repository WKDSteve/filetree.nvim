-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil
-- TESTS/linked_buffer_badges_spec.lua -- the marks of an open file (opened, unsaved, diagnostics) are on its node when
-- the tree and the buffer name its folder differently: one through a link, the other by its real name. Windows keeps
-- the link in the name of a buffer. So does Neovim elsewhere when the link was not there yet as the buffer got its
-- name, so no name is made up here.
--
--   nvim --clean --headless -u NONE -l TESTS/linked_buffer_badges_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local link, by_link
local T = dofile(here .. "/native_drive.lua")({
  name = "linked_buffer_badges_spec",
  setup = { native = { watch = false } },
  features = {
    file_watcher = { enabled = false },
    auto_reveal = { enabled = false },
    cwd_sync = { enabled = false },
    opened_sync = { enabled = true },
    lsp_diagnostics = { enabled = true, debounce_ms = 20 },
  },
  files = { "sub/a.md", "sub/b.md", "sub/c.md", "README.md" },
  before_setup = function(T)
    link = T.norm(vim.uv.fs_realpath(vim.fn.tempname():match("^(.*)[/\\]"))) .. "/ft_badges_link"
    by_link = vim.fn.bufadd(link .. "/sub/a.md")
    vim.fn.bufload(by_link) -- before the link: Neovim 0.13 raises E812 for a name that leads elsewhere now
  end,
})
local eq, dir, adapter = T.eq, T.dir, T.adapter

if not vim.uv.fs_symlink(dir, link, { dir = true, junction = true }) then
  T.na("this system lets this user make no link")
  T.finish()
  return
end

local by_name = vim.fn.bufadd(dir .. "/sub/b.md")
local ns = vim.api.nvim_create_namespace("linked_buffer_badges_spec")
for _, buf in ipairs({ by_link, by_name }) do
  vim.fn.bufload(buf)
  vim.bo[buf].buflisted = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "unsaved" })
  vim.diagnostic.set(ns, buf, {
    { lnum = 0, col = 0, message = "x", severity = vim.diagnostic.severity.ERROR },
  })
end

---What is drawn on the nodes of the tree at `root`.
---@param root string
---@return table<string, { unsaved: boolean, error: boolean }>
local function marks(root)
  adapter.open_reveal(root .. "/sub/c.md", 0, root)
  T.settle(400)
  eq("(the tree shows the folder as it was given)", adapter.get_root_path(), root)
  local out = {}
  for _, name in ipairs({ "a.md", "b.md", "c.md" }) do
    local drawn = T.drawn_at(root .. "/sub/" .. name)
    out[name] = {
      unsaved = drawn.text:find("[+]", 1, true) ~= nil,
      error = drawn.text:gsub("%[%+%]", ""):find("1") ~= nil,
    }
  end
  return out
end

local want = {
  ["a.md"] = { unsaved = true, error = true },
  ["b.md"] = { unsaved = true, error = true },
  ["c.md"] = { unsaved = false, error = false },
}
eq("the tree by the real name: both files are marked, the third is not", marks(dir), want)
eq("the tree through the link: too", marks(link), want)

for _, buf in ipairs({ by_link, by_name }) do
  vim.api.nvim_buf_delete(buf, { force = true })
end
-- out of the folder before it goes: Windows keeps the working directory of a process
vim.cmd("cd " .. vim.fn.fnameescape(vim.fn.fnamemodify(here, ":h")))
vim.uv.fs_unlink(link)
T.finish()
