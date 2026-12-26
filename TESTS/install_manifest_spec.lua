---@diagnostic disable: need-check-nil
-- install_manifest_spec.lua -- the trash-put entry of docs/install.json against what the trash code does: it is a
-- Linux program (macOS calls `trash` or Finder, so no macOS package manager may offer it), and without it the
-- files still go to the trash.
--
-- Usage: nvim --clean --headless -u NONE -l TESTS/install_manifest_spec.lua

local here = vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, "S").source:sub(2)))
local t = dofile(here .. "/fake_tree.lua")
local root = vim.fs.dirname(here)

local function read(rel)
  return table.concat(vim.fn.readfile(root .. "/" .. rel), "\n")
end

local entry
for _, tool in ipairs(vim.json.decode(read("docs/install.json")).tools) do
  if tool.bin == "trash-put" then entry = tool end
end

local code = read("lua/filetree/features/fileops/trash/platform.lua")
local mac =
  code:sub(code:find("local function trash_mac(", 1, true), code:find("-- ── Linux", 1, true))
t.eq("the macOS code does not call trash-put", mac:find('"trash-put"', 1, true), nil)
t.eq("... so no macOS package manager offers it", entry.pkg.brew, nil)
-- Without any tool the feature stays on, on Linux: the XDG trash of the plugin.
local real_executable = vim.fn.executable
---@diagnostic disable-next-line: duplicate-set-field
vim.fn.executable = function()
  return 0
end
package.loaded["filetree.util.platform"] = {
  is_windows = function()
    return false
  end,
  is_wsl = function()
    return false
  end,
  is_mac = function()
    return false
  end,
  is_linux = function()
    return true
  end,
}
local platform = require("filetree.features.fileops.trash.platform")
t.eq("Linux without a tool: the feature is on", platform.available(), true)
t.eq("... with the built-in XDG trash", platform.backend_name(), "XDG trash (built in)")
vim.fn.executable = real_executable
t.eq("... and the entry says so", entry.why:find("built-in XDG trash", 1, true) ~= nil, true)
t.eq("... not that it is off", entry.why:find("switches itself off", 1, true), nil)

local ok, spec = pcall(require, "lib.nvim.deps.spec")
if ok then
  local loaded = spec.load(root .. "/docs/install.json")
  t.eq("lib.nvim reads the file: both tools", loaded and #loaded.tools, 2)
  t.eq("... without an error", loaded and #loaded.errors, 0)
else
  print("n/a  this lib.nvim has no lib.nvim.deps.spec")
end

t.finish("install_manifest_spec")
