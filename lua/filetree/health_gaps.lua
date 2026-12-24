---@module 'filetree.health_gaps'
---@brief Features that are switched on and do nothing because the active adapter lacks an optional method.
---@description
--- `:checkhealth filetree` asks `of` for them. What a feature needs is named here once; a spec reads the sources of the
--- features and fails when one of them guards on an optional adapter method this table does not name, so the list cannot
--- fall behind the code unnoticed.

local M = {}

---The optional adapter methods (`@types/adapter.lua`) without which a feature, or the named part of it, does nothing.
---`of` names the part when the rest of the feature works; `when` says whether that part is configured at all.
---`without` names a flag an adapter carries to say that it has the method but not the facts the feature reads.
---@type { feature: string, needs: string[], without?: string, of?: string, when?: fun(cfg: table): boolean }[]
M.NEEDS = {
  { feature = "git_status", needs = { "get_node_at_line" } },
  { feature = "lsp_diagnostics", needs = { "get_node_at_line" } },
  { feature = "size_info", needs = { "get_node_at_line" } },
  { feature = "link_marker", needs = { "get_node_at_line" }, without = "no_links" },
  { feature = "copy_move", needs = { "get_node_at_line" }, of = "the clipboard marker" },
  {
    feature = "filter",
    needs = { "get_node_at_line" },
    of = "dimming the lines that do not match",
  },
  { feature = "opened_sync", needs = { "redraw" } },
  {
    feature = "current_hl",
    needs = { "sign_node" },
    of = "the icon",
    when = function(cfg)
      return cfg.icon ~= nil and cfg.icon ~= ""
    end,
  },
  {
    feature = "session",
    needs = { "get_expanded_paths", "expand_paths" },
    of = "restoring the open folders",
  },
}

---One entry per feature that is enabled and inert on `adapter`, in the order of `NEEDS`.
---@param adapter table
---@param is_enabled fun(feature: string): boolean
---@param config_of? fun(feature: string): table
---@return { feature: string, missing: string[], of?: string }[]
function M.of(adapter, is_enabled, config_of)
  local out = {}
  for _, need in ipairs(M.NEEDS) do
    local missing = {}
    for _, method in ipairs(need.needs) do
      if type(adapter[method]) ~= "function" then missing[#missing + 1] = method end
    end
    if #missing == 0 and need.without and adapter[need.without] then
      missing[1] = "is_link on its nodes"
    end
    if #missing > 0 and is_enabled(need.feature) then
      if not need.when or need.when(config_of and config_of(need.feature) or {}) then
        out[#out + 1] = { feature = need.feature, missing = missing, of = need.of }
      end
    end
  end
  return out
end

return M
