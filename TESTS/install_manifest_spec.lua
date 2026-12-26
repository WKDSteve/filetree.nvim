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
-- The XDG fallback in the code is not reached without a tool: `available()` keeps the feature off.
local available = code:sub((code:find("function M.available()", 1, true)))
available = available:sub(1, (available:find("\nend", 1, true)))
for _, tool in ipairs({ "gio", "trash-put", "trash" }) do
  t.eq(
    "without " .. tool .. " and the others the feature is off",
    available:find('executable("' .. tool .. '")', 1, true) ~= nil,
    true
  )
end
t.eq("... and the entry says so", entry.why:find("switches itself off", 1, true) ~= nil, true)

local ok, spec = pcall(require, "lib.nvim.deps.spec")
if ok then
  local loaded = spec.load(root .. "/docs/install.json")
  t.eq("lib.nvim reads the file: both tools", loaded and #loaded.tools, 2)
  t.eq("... without an error", loaded and #loaded.errors, 0)
else
  print("n/a  this lib.nvim has no lib.nvim.deps.spec")
end

t.finish("install_manifest_spec")
