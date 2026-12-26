---@module 'filetree.config.top_level'
--- The top-level `autocmds` table: switch a feature's autocommands off. What the user wrote under
--- `features.<name>` wins, then the top level, then the feature's default.

local M = {}

-- ── autocmds ─────────────────────────────────────────────────────────────────

---`autocmds = { auto_reveal = false }` sets `autocmds_enabled = false` on that feature, unless the
---feature's own table says otherwise.
---@param cfg table
function M.apply_autocmds(cfg)
  if type(cfg.autocmds) ~= "table" or type(cfg.features) ~= "table" then return end
  local features = require("filetree.features").FEATURES
  for name, value in pairs(cfg.autocmds) do
    if value == false and features[name] and features[name].autocmds then
      cfg.features[name] = cfg.features[name] or {}
      if cfg.features[name].autocmds_enabled == nil then
        cfg.features[name].autocmds_enabled = false
      end
    end
  end
end

-- ── unknown names ────────────────────────────────────────────────────────────

---@type table<string, true>  what was already reported in this session
local reported = {}

---One message about the names in `autocmds` that nothing answers to, or nil. A name is reported
---once per session.
---@param cfg table
---@return string?
function M.unknown(cfg)
  if type(cfg.autocmds) ~= "table" then return nil end
  local features = require("filetree.features").FEATURES
  local names = {}
  for name in pairs(cfg.autocmds) do
    name = tostring(name)
    if not (features[name] and features[name].autocmds) and not reported[name] then
      reported[name] = true
      names[#names + 1] = name
    end
  end
  if #names == 0 then return nil end
  table.sort(names)
  return ("ignored -- autocmds: no feature with autocommands is called '%s'"):format(
    table.concat(names, "', '")
  )
end

return M
