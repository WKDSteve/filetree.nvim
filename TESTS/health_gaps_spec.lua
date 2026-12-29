-- health_gaps_spec.lua -- `:checkhealth filetree` names the enabled features that do nothing on the active adapter
-- (`filetree.health_gaps`), and the table behind it covers every guard the features have.
--
-- Usage (from the repo root):
--   nvim --clean --headless -u NONE -l TESTS/health_gaps_spec.lua
--
-- Exit 0 = all passed, 1 = a check failed.

-- never the Neovim folders of the person, also when started directly (TESTS/own_dirs.lua)
dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/own_dirs.lua")

local this = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(this, ":p:h:h")
vim.opt.rtp:prepend(root)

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

local gaps = require("filetree.health_gaps")
local function all()
  return true
end
local noop = function() end

local function names(list)
  return table.concat(
    vim.tbl_map(function(g)
      return g.feature
    end, list),
    " "
  )
end

local full = {
  hl_groups = {},
  toggle_at = noop,
  collapse_all = noop,
  set_sort = noop,
  get_sort = noop,
  get_node_at_line = noop,
  redraw = noop,
  sign_node = noop,
  get_expanded_paths = noop,
  expand_paths = noop,
}
check("a full adapter has no gap", #gaps.of(full, all) == 0, names(gaps.of(full, all)))

local linkless = gaps.of(vim.tbl_extend("force", full, { no_links = true }), all)
check(
  "an adapter that cannot tell links: only the link marker is a gap",
  #linkless == 1 and linkless[1].feature == "link_marker" and #linkless[1].missing == 1,
  names(linkless)
)

---@return table<string, true>
local function registry_names()
  local out = {}
  for _, list in pairs(require("filetree.features").by_category()) do
    for _, name in ipairs(list) do
      out[name] = true
    end
  end
  return out
end

local flat = gaps.of({}, all, function()
  return { icon = "*", highlights_isolate = true, collapse_on_toggle = true }
end)
check("an adapter without the methods has one per entry", #flat == #gaps.NEEDS, names(flat))
check("a missing method is named", flat[1].missing[1] == "get_node_at_line")
check("a disabled feature is no gap", #gaps.of({}, function()
  return false
end) == 0)
check("no icon configured, no gap for it", not names(gaps.of({}, all, function()
  return { icon = "" }
end)):find("current_hl", 1, true))

-- the contract: every optional field is in one of the two tables, and they name no other
local optional = {}
do
  local in_class = false
  for _, line in ipairs(vim.fn.readfile(root .. "/lua/filetree/@types/adapter.lua")) do
    if line:find("^%-%-%-@class ") then in_class = line:find("FiletreeAdapter%f[%W]") ~= nil end
    if line:find("^%-%-%-@alias ") then in_class = false end
    local field = in_class and line:match("^%-%-%-@field ([%w_]+)%?")
    if field then optional[field] = true end
  end
end
check("the contract was read", vim.tbl_count(optional) > 15, tostring(vim.tbl_count(optional)))
local classified = {}
for field in pairs(gaps.FALLBACK) do
  classified[field] = "FALLBACK"
end
for _, need in ipairs(gaps.NEEDS) do
  for _, field in ipairs(need.needs) do
    check(field .. " is not in both tables", classified[field] ~= "FALLBACK")
    classified[field] = "NEEDS"
  end
end
for field in pairs(optional) do
  check(
    field .. " of the contract is a gap (NEEDS) or has a way without it (FALLBACK)",
    classified[field] ~= nil
  )
end
for field, where in pairs(classified) do
  check(field .. " (" .. where .. ") is an optional field of the contract", optional[field] == true)
end
local known = registry_names()
for _, need in ipairs(gaps.NEEDS) do
  check(need.feature .. " is a feature", known[need.feature] == true)
end

-- every guard of a feature on one of these methods is in the table
local methods = {}
for _, need in ipairs(gaps.NEEDS) do
  for _, m in ipairs(need.needs) do
    methods[m] = true
  end
end
local listed = {}
for _, need in ipairs(gaps.NEEDS) do
  listed[need.feature] = listed[need.feature] or {}
  for _, m in ipairs(need.needs) do
    listed[need.feature][m] = true
  end
end
local registry = require("filetree.features")
local seen = 0
for _, names_of in pairs(registry.by_category()) do
  for _, feature in ipairs(names_of) do
    local mod = registry.FEATURES and registry.FEATURES[feature] and registry.FEATURES[feature].mod
    local dirs = vim.fn.glob(root .. "/lua/filetree/features/*/" .. feature, false, true)
    local file = mod and (root .. "/lua/" .. mod:gsub("%.", "/") .. "/init.lua")
      or (dirs[1] and dirs[1] .. "/init.lua")
    if file and vim.uv.fs_stat(file) then
      seen = seen + 1
      local source = table.concat(vim.fn.readfile(file), "\n")
      for method in pairs(methods) do
        local guarded = source:find("adapter%." .. method .. "%f[^%w_]")
        if guarded and not (listed[feature] or {})[method] then
          check(feature .. " guards on " .. method .. " and is in the table", false)
        end
      end
    end
  end
end
check("the feature sources were read", seen > 30, tostring(seen))

print(("\n%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
