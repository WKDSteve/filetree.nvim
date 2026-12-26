---@module 'filetree.features.nav.layout_guard'
--- Ensure an editor window always exists when the tree is the only window.
---
--- When the user closes all editor windows but leaves the tree open, this
--- feature automatically opens a new empty window so the user is never
--- trapped inside the tree with no place to edit files.

local au = require("filetree.util.autocmd")
local window = require("filetree.util.window")

local M = {}

---Option schema (see `filetree.config.schema`): exactly what
---`features.layout_guard` accepts. Keep it in step with the keys this module reads;
---`TESTS/config_schema.lua` fails when it drifts.
---@type FiletreeSchema
M.SCHEMA = {
  delay_ms = { "number", min = 0 },
}

---@type integer?
local _augroup = nil

---Create an empty editor window next to the tree — on the side AWAY from it.
---@param adapter FiletreeAdapter
local function ensure_editor(adapter)
  -- Count normal (non-tree) windows
  local tree_winid = adapter.get_winid()
  local normal_wins = 0
  for _, winid in ipairs(vim.api.nvim_list_wins()) do
    if winid ~= tree_winid then
      local cfg = vim.api.nvim_win_get_config(winid)
      if cfg.relative == "" then -- not a floating window
        normal_wins = normal_wins + 1
      end
    end
  end

  if normal_wins > 0 then return end
  -- In the "current" position the tree took the place of the editor window, and a file opened from
  -- it takes that place back: nobody is trapped, and a second window is one the user did not ask for.
  if adapter.get_position and adapter.get_position() == "current" then return end

  -- Pinned to the edge opposite the tree. A bare `:vsplit` here would follow
  -- 'splitright' relative to the (now full-width) tree window, so with the
  -- default `splitright = false` the new window landed on the tree's LEFT —
  -- leaving a left sidebar sitting on the right of the screen afterwards. The
  -- guard fires from BufDelete/WinClosed, which routinely happens while a
  -- picker float is up, so this looked like "the tree jumps sides now and then
  -- after using a picker".
  --
  -- The tree is left for a window nobody opened a file in: `close_on_open` would take that for an
  -- open from the tree and close the very tree this window is for.
  if vim.api.nvim_get_current_win() == tree_winid then
    local coo = require("filetree.features").require("close_on_open")
    if coo and type(coo.hold) == "function" then coo.hold() end
  end
  window.open_editor_window(adapter, { empty = true })
end

---@param config FiletreeLayoutGuardConfig
---@param adapter FiletreeAdapter
function M.setup(config, adapter)
  if not config.enabled then return end

  local delay = config.delay_ms or 50

  au.del_group(_augroup)
  _augroup = au.group("filetree_layout_guard", true)
  if config.autocmds_enabled == false then return end

  au.acmd({ "BufDelete", "BufWipeout", "WinClosed" }, {
    group = _augroup,
    desc = "[filetree] Keep an editor window alive next to the tree",
    callback = function()
      vim.defer_fn(function()
        if not adapter.is_open() then return end
        ensure_editor(adapter)
      end, delay)
    end,
  })
end

function M.teardown()
  if _augroup then
    au.del_group(_augroup)
    _augroup = nil
  end
end

return M
