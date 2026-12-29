-- TESTS/own_dirs.lua -- points Neovim's data, state, cache and config folders at throwaway ones.
--
-- Not a spec (no `_spec` in the name). filetree keeps sessions.json and backups/ below stdpath("data"). A script that is
-- started directly (`nvim --headless -u NONE -l TESTS/<file>.lua`) would write them into the folders of whoever runs it;
-- only scripts/test.sh has a sandbox around it. stdpath() reads the environment at every call, so this has to run
-- before filetree asks for a path. The folders are below Neovim's own temp folder, which goes when the process ends. A
-- child process inherits them.
--
--   local own_dirs = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/own_dirs.lua")
--
-- fake_tree.lua, native_drive.lua and top_level_fixture.lua load it, any other script that loads `filetree` or
-- `filetree.features` does so itself: own_dirs_spec.lua fails otherwise. Loading it again changes nothing.

local KEY = "TESTS.own_dirs"
if package.loaded[KEY] then return package.loaded[KEY] end

---@class Filetree.Tests.OwnDirs
---@field data string  the data folder from before: a plugin manager's checkouts are looked up there
---@field root string  the folder that holds the throwaway ones
local M = {
  data = vim.fs.normalize(vim.fn.stdpath("data") --[[@as string]]),
  root = vim.fs.normalize(vim.fn.tempname()),
}

for _, name in ipairs({ "data", "state", "cache", "config" }) do
  local dir = M.root .. "/" .. name
  vim.fn.mkdir(dir, "p")
  vim.env["XDG_" .. name:upper() .. "_HOME"] = dir
end

package.loaded[KEY] = M
return M
