---@module 'filetree.features.ui.window_size_cycler'
---@brief Manually cycle the tree sidebar width through preset sizes.
---@description
--- Binds a key (default `w`) in the tree buffer.  Each press advances
--- through the configured size presets in order:
---   normal → large → small → normal → …
---
--- The cycle starts at whichever preset is closest to the current width.
--- Integrates cleanly with auto_resize: the cycler just sets the window
--- width directly; auto_resize may overwrite it on VimResized.
---
--- Config:
---   enabled  boolean
---   keymap   string?     Key in tree buffer (default "w").
---   sizes    integer[]   Width presets to cycle through (default { 30, 50, 15 }).

local notify = require("filetree.util.notify").create("[filetree.window_size_cycler]")
local bind = require("filetree.util.bind")
local window = require("filetree.util.window")

local M = {}

---@type FiletreeWindowSizeCyclerConfig
local DEFAULTS = {
  enabled = false,
  keymap = "w",
  sizes = { 30, 50, 15 },
}

---@type FiletreeWindowSizeCyclerConfig
local _cfg = vim.deepcopy(DEFAULTS)

---Option schema (see `filetree.config.schema`): exactly what
---`features.window_size_cycler` accepts. Keep it in step with the keys this module reads;
---`TESTS/config_schema.lua` fails when it drifts.
---@type FiletreeSchema
M.SCHEMA = {
  keymap = "keymap",
  sizes = { "table", of = { "number", min = 1 } },
}

---@type FiletreeAdapter?
local _adapter = nil

---@type integer  0-based index into _cfg.sizes
local _idx = 0

-- ── Helpers ───────────────────────────────────────────────────────────────────

local function get_winid()
  return _adapter and _adapter.get_winid and _adapter.get_winid() or -1
end

local function current_width()
  local winid = get_winid()
  if winid > 0 and vim.api.nvim_win_is_valid(winid) then
    return vim.api.nvim_win_get_width(winid)
  end
  return _cfg.sizes[1] or 30
end

local function apply_width(w)
  local winid = get_winid()
  if winid > 0 and vim.api.nvim_win_is_valid(winid) then window.set_width(winid, w) end
end

local function nearest_idx()
  local w = current_width()
  local best, best_d = 0, math.huge
  for i, sz in ipairs(_cfg.sizes) do
    local d = math.abs(sz - w)
    if d < best_d then
      best_d = d
      best = i
    end
  end
  return best
end

-- ── Public API ────────────────────────────────────────────────────────────────

---With no count prefix, advances one step through the configured sizes as
---before. With an explicit count N (`5w`), jumps directly to preset index N
---(clamped to the table's bounds) instead of advancing N steps from wherever
---the cycle currently is — `vim.v.count`, not `vim.v.count1`, specifically so
---"no prefix" (0) and "explicit target index" (>0) stay distinguishable.
function M.cycle()
  local sizes = _cfg.sizes
  if not sizes or #sizes == 0 then
    notify.warn("No sizes configured")
    return
  end
  local count = vim.v.count
  if count > 0 then
    _idx = math.max(1, math.min(#sizes, count))
  else
    -- Advance from current position
    _idx = (_idx % #sizes) + 1
  end
  apply_width(sizes[_idx])
end

-- ── Setup ─────────────────────────────────────────────────────────────────────

---@param config FiletreeWindowSizeCyclerConfig
---@param adapter FiletreeAdapter
function M.setup(config, adapter)
  if not config.enabled then return end
  _cfg = vim.tbl_deep_extend("force", vim.deepcopy(DEFAULTS), config)
  _adapter = adapter

  -- Start at the preset closest to the current window width
  _idx = nearest_idx()

  bind.bind("window_size_cycler", _cfg, {
    {
      name = "cycle",
      field = "keymap",
      rhs = M.cycle,
      desc = "cycle tree width (count N: jump to preset N)",
    },
  })
end

function M.teardown()
  _adapter = nil
end

return M
