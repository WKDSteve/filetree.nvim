---@module 'filetree.config.top_level'
--- The two top-level switches that reach into features: `keymaps` (move or drop a key by what it
--- is) and `autocmds` (switch a feature's autocommands off).
---
--- Precedence for both: what the user wrote under `features.<name>` wins, then the top level, then
--- the feature's default.

local key_defaults = require("filetree.config.keys")

local M = {}

-- ── Reading and writing a "keymaps.copy" style field ─────────────────────────

---@param t any
---@param path string
---@return any
local function get(t, path)
  for part in path:gmatch("[^.]+") do
    if type(t) ~= "table" then return nil end
    t = t[part]
  end
  return t
end

---@param t table
---@param path string
---@param value any
local function set(t, path, value)
  local parts = vim.split(path, ".", { plain = true })
  for i = 1, #parts - 1 do
    if type(t[parts[i]]) ~= "table" then t[parts[i]] = {} end
    t = t[parts[i]]
  end
  t[parts[#parts]] = value
end

---One spelling per key: `<c-x>` is `<C-x>`, and `<leader>` is the leader of now.
---@param lhs string
---@return string
local function canon(lhs)
  local function leader(value)
    return (type(value) == "string" and value ~= "") and value or "\\"
  end
  lhs = lhs:gsub("<[Ll][Ee][Aa][Dd][Ee][Rr]>", function()
    return leader(vim.g.mapleader)
  end)
  lhs = lhs:gsub("<[Ll][Oo][Cc][Aa][Ll][Ll][Ee][Aa][Dd][Ee][Rr]>", function()
    return leader(vim.g.maplocalleader)
  end)
  return require("filetree.util.key_conflicts").canon(lhs)
end

---The user's `keymaps`, by canonical key. Two spellings of one key: the last in sort order wins.
---@param remap table
---@return table<string, any>
local function by_key(remap)
  local names = {}
  for name in pairs(remap) do
    if type(name) == "string" and name ~= "" then names[#names + 1] = name end
  end
  table.sort(names)
  local out = {}
  for _, name in ipairs(names) do
    out[canon(name)] = remap[name]
  end
  return out
end

---Every key a user wrote into a feature's own table: fields named `keymap*`, everything in a
---`keymaps` table.
---@param t table
---@param all boolean  inside a `keymaps` table
---@param out table<string, true>
local function user_keys(t, all, out)
  for k, v in pairs(t) do
    local is_key = all or (type(k) == "string" and k:match("^keymap") ~= nil)
    if type(v) == "table" then
      user_keys(v, all or k == "keymaps", out)
    elseif type(v) == "string" and v ~= "" and is_key then
      out[canon(v)] = true
    end
  end
end

-- ── keymaps ──────────────────────────────────────────────────────────────────

---Apply `cfg.keymaps` to every key the user did not set on the feature itself.
---@param cfg table            the merged config; changed in place
---@param own table            the user's own `features` table
function M.apply_keymaps(cfg, own)
  local remap = cfg.keymaps
  if type(remap) ~= "table" or next(remap) == nil or type(cfg.features) ~= "table" then return end
  local to = by_key(remap)

  local function move(feature, path, default)
    if get(own[feature], path) ~= nil then return end
    local current = get(cfg.features[feature], path)
    if current == nil then current = default end
    if type(current) ~= "string" or current == "" then return end
    local target = to[canon(current)]
    if target == nil then return end
    cfg.features[feature] = cfg.features[feature] or {}
    set(cfg.features[feature], path, target)
  end

  for feature, fields in pairs(key_defaults) do
    for path, default in pairs(fields) do
      move(feature, path, default)
    end
  end
end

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

---@param list string[]
---@param kind string
---@param name string
local function note(list, kind, name)
  local id = kind .. "\0" .. name
  if reported[id] then return end
  reported[id] = true
  list[#list + 1] = name
end

---One message about the names in `keymaps` and `autocmds` that nothing answers to, or nil. A name
---is reported once per session.
---@param cfg table
---@param own table  the user's own `features` table
---@return string?
function M.unknown(cfg, own)
  local autocmds, keys = {}, {}

  if type(cfg.autocmds) == "table" then
    local features = require("filetree.features").FEATURES
    for name in pairs(cfg.autocmds) do
      if not (features[name] and features[name].autocmds) then
        note(autocmds, "autocmds", tostring(name))
      end
    end
  end

  if type(cfg.keymaps) == "table" and next(cfg.keymaps) ~= nil then
    local known = {}
    for _, fields in pairs(key_defaults) do
      for _, default in pairs(fields) do
        known[canon(default)] = true
      end
    end
    user_keys(own, false, known)
    for name in pairs(cfg.keymaps) do
      if type(name) ~= "string" or name == "" or not known[canon(name)] then
        note(keys, "keymaps", tostring(name))
      end
    end
  end

  local parts = {}
  local function add(list, text)
    if #list == 0 then return end
    table.sort(list)
    parts[#parts + 1] = text:format("'" .. table.concat(list, "', '") .. "'")
  end
  add(autocmds, "autocmds: no feature with autocommands is called %s")
  add(keys, "keymaps: no filetree key is %s (the tree plugin's own keys: adapter_keymaps)")
  if #parts == 0 then return nil end
  return "ignored -- " .. table.concat(parts, "; ")
end

return M
