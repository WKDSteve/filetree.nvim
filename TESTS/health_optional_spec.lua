-- Test code: when something here comes back nil the file must crash and name it.
---@diagnostic disable: need-check-nil
-- health_optional_spec.lua -- `:checkhealth filetree` lists only optional
-- dependencies the code really loads. markdown.nvim is not one: link updates on
-- rename/move/delete run through filetree's own provider
-- (`filetree.refs.providers.markdown`), so a "markdown.nvim ... not installed"
-- line would be a permanent false hint.
--
-- Usage (from the repo root):
--   nvim --clean --headless -u NONE -l TESTS/health_optional_spec.lua
--
-- Exit 0 = all passed, 1 = a check failed.

local this = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(this, ":p:h:h")
vim.opt.rtp:prepend(root)

local function prepend_dep(envs, sibling, lazy_name, marker)
  local candidates = {}
  for _, env in ipairs(envs) do
    local v = vim.env[env]
    if v and v ~= "" then candidates[#candidates + 1] = v end
  end
  candidates[#candidates + 1] = vim.fn.fnamemodify(root, ":h") .. "/" .. sibling
  candidates[#candidates + 1] = vim.fn.stdpath("data") .. "/lazy/" .. lazy_name
  for _, c in ipairs(candidates) do
    if vim.fn.isdirectory(c .. marker) == 1 then
      vim.opt.rtp:prepend(c)
      return
    end
  end
end
prepend_dep({ "FILETREE_LIB_NVIM", "LIB_NVIM_PATH" }, "lib.nvim", "lib.nvim", "/lua/lib")
prepend_dep({ "FILETREE_UI_NVIM", "UI_NVIM_PATH" }, "ui.nvim", "ui.nvim", "/lua/ui")
vim.g.lib_nvim_deps_disable_first_run = true

local passed, failed = 0, 0
local function check(name, ok, detail)
  if ok then
    passed = passed + 1
    print("  ok   " .. name)
  else
    failed = failed + 1
    print("  FAIL " .. name .. (detail and ("  — " .. detail) or ""))
  end
end

require("filetree.config").setup({}) -- health.check() stops early on an empty config

-- Record every line health.check() reports instead of writing a report buffer.
local lines = {}
local orig = {}
for _, fn in ipairs({ "start", "ok", "info", "warn", "error" }) do
  orig[fn] = vim.health[fn]
  vim.health[fn] = function(msg)
    lines[#lines + 1] = tostring(msg)
  end
end
-- spotlight.nvim as lazy.nvim lists it before it is loaded
local spotlight_loads = 0
package.preload["spotlight"] = function()
  spotlight_loads = spotlight_loads + 1
  return {}
end
package.loaded["lazy.core.config"] = { plugins = { ["spotlight.nvim"] = { dir = root } } }
package.loaded["filetree.health"] = nil
local ok_call, err = pcall(require("filetree.health").check)
for fn, f in pairs(orig) do
  vim.health[fn] = f
end

check("health.check() runs", ok_call, tostring(err))
local saw_optional, saw_markdown, saw_gitsuite = false, false, false
for _, l in ipairs(lines) do
  if l:find("optional dependencies", 1, true) then saw_optional = true end
  if l:lower():find("markdown.nvim", 1, true) then saw_markdown = true end
  if l:find("gitsuite.nvim (diff and blame", 1, true) then saw_gitsuite = true end
end
check("the optional-dependencies section is reported", saw_optional)
check(
  "nui.nvim (tree_integrity) has its line",
  table.concat(lines, "\n"):find("nui.nvim (tree_integrity", 1, true) ~= nil
)
check("markdown.nvim is not listed as an optional dependency", not saw_markdown)
check("gitsuite.nvim, which the git view loads, has its line", saw_gitsuite)
local saw_spotlight = false
for _, l in ipairs(lines) do
  if l:find("spotlight.nvim (menu entry", 1, true) and l:find("found", 1, true) then
    saw_spotlight = true
  end
end
check("spotlight.nvim, whose menu entry is left out without it, has its line", saw_spotlight)
check("... and asking does not load it", spotlight_loads == 0)

print(("\nfiletree.nvim health_optional: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
  vim.cmd("cq")
else
  vim.cmd("qa!")
end
