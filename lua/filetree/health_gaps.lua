---@module 'filetree.health_gaps'
---@brief Features that are switched on and do nothing because the active adapter lacks an optional method.
---@description
--- `:checkhealth filetree` asks `of` for them. The adapter contract (`@types/adapter.lua`) is what the two tables below
--- follow: every optional field of it is either in `NEEDS` (some feature does nothing without it) or in `FALLBACK` (with
--- what happens instead). `TESTS/health_gaps_spec.lua` reads the contract and the sources of the features and fails when
--- a field is in neither, when a table names one the contract does not have, or when a feature uses one of `NEEDS`
--- without an entry of its own. So neither a new adapter method nor a new use of one gets past the list unnoticed.

local M = {}

---The optional fields of the adapter without which a feature, or the named part of it, does nothing.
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
  { feature = "sort_cycle", needs = { "set_sort", "get_sort" } },
  { feature = "tree_toggle", needs = { "toggle_at" } },
  { feature = "collapse_all", needs = { "collapse_all" } },
  {
    feature = "tree_toggle",
    needs = { "collapse_all" },
    of = "closing the folders when it opens",
    when = function(cfg)
      return cfg.collapse_on_toggle == true
    end,
  },
  {
    feature = "window_style",
    needs = { "hl_groups" },
    of = "isolating the highlights",
    when = function(cfg)
      return cfg.highlights_isolate == true
    end,
  },
}

---The optional fields nothing stops working without, and why: no gap to report.
---@type table<string, string>
M.FALLBACK = {
  filetypes = "the filetypes of every known tree are used",
  no_links = "a flag, read through `without` above",
  get_position = "the side is read from the column of the window; the context menu opens at the mouse",
  open_root = "`:Filetree open <dir>` calls set_root, which opens the closed tree there",
  redraw_soon = "no feature calls it",
  unsign_node = "belongs to sign_node",
  on_render = "marks are drawn on the events of the buffer only",
  get_state = "for the native way of the filter and the own tree; the filter dims instead",
  install_reveal_guard = "guards a reveal of neo-tree; the others have none to guard",
  hidden_at_cursor = "only the own tree shows entries a sparse checkout leaves out",
  get_view = "views are of the own tree; a caller asks for the function first",
  show_view = "as get_view",
  get_open_nodes = "as get_view",
  knows_open_nodes = "as get_view",
  set_open_nodes = "as get_view",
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
      if adapter[method] == nil then missing[#missing + 1] = method end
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
