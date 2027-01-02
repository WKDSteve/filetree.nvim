---@module 'filetree.features.fileops.open_variants'
--- Alternate ways to open the current node besides the adapter's default <CR>.
---
--- Covers the handful of "open elsewhere" actions that don't fit any other
--- feature: split/vsplit/new-tab, silently adding the file to the buffer
--- list without moving focus off the tree, and collapsing a directory that
--- the adapter's own <CR> can only ever expand.
---
--- Splits/tabs never touch the tree window itself -- they resolve (or open)
--- a real editor window first, the same way smart_create avoids hijacking
--- the tree window when writing a new file.
---
--- Keymaps (in tree buffer, default):
---   sg      Open in a vertical split
---   sv      Open in a horizontal split
---   st      Open in a new tab
---   gb      Add to buffer list without switching focus (badd)
---   <S-CR>  On a directory: collapse it (adapter.collapse_node). On a file:
---           same as gb.

local notify = require("filetree.util.notify").create("[filetree.open_variants]")

local bufutil = require("filetree.util.buffer")
local window = require("filetree.util.window")
local bind = require("filetree.util.bind")
local M = {}

---@type FiletreeOpenVariantsConfig
local DEFAULTS = {
  enabled = false,
  keymap_vsplit = "sg",
  keymap_split = "sv",
  keymap_tabnew = "st",
  keymap_badd = "gb",
  keymap_badd_alt = "<S-CR>",
}

---@type FiletreeOpenVariantsConfig
local _cfg = vim.deepcopy(DEFAULTS)

---Option schema (see `filetree.config.schema`): exactly what
---`features.open_variants` accepts. Keep it in step with the keys this module reads;
---`TESTS/config_schema.lua` fails when it drifts.
---@type FiletreeSchema
M.SCHEMA = {
  keymap_vsplit = "keymap",
  keymap_split = "keymap",
  keymap_tabnew = "keymap",
  keymap_badd = "keymap",
  keymap_badd_alt = "keymap",
}

---@type FiletreeAdapter?
local _adapter = nil

---@internal
---@return string?
local function current_file_path()
  if not _adapter then return nil end
  local node = _adapter.get_current_node()
  if not node or node.type ~= "file" then return nil end
  return node.path
end

---Move focus to a real editor window (creating one if none exists), then run
---`cmd` there. Splitting/tabbing from the tree window itself would split the
---tree, not the editor.
---@internal
---@param cmd "split"|"vsplit"
local function open_in_editor(cmd)
  local path = current_file_path()
  if not path or require("filetree.util.open_literal").refuse_pipe(path) then return end

  local tree_win = _adapter and _adapter.get_winid and _adapter.get_winid()
  local win = bufutil.find_editor_win(tree_win)
  if win then
    vim.api.nvim_set_current_win(win)
  else
    -- Away from the tree's side, not wherever 'splitright' points: splitting the
    -- tree window itself with a bare `:vsplit` visually flips the sidebar to the
    -- other side of the screen.
    window.open_editor_window(_adapter)
  end
  require("filetree.util.open_literal").open(path, { cmd = cmd })
end

function M.open_vsplit()
  open_in_editor("vsplit")
end
function M.open_split()
  open_in_editor("split")
end

function M.open_tabnew()
  local path = current_file_path()
  if not path or require("filetree.util.open_literal").refuse_pipe(path) then return end
  require("filetree.util.open_literal").open(path, { cmd = "tabedit" })
end

---Add the current node to the buffer list without switching focus away from
---the tree (neo-tree's own "open_badd" command semantics).
function M.open_badd()
  local path = current_file_path()
  if not path then return end
  -- bufadd() creates the buffer with 'buflisted' off, so it never shows up in
  -- :ls, :bnext or any tab-cycling keymap. `:badd` sets the flag; do the same.
  local bufnr = vim.fn.bufadd(path)
  vim.bo[bufnr].buflisted = true
  notify.info("Added to buffer list: " .. vim.fn.fnamemodify(path, ":~:."))
end

---`<S-CR>`: `open_badd` for a file. For a directory there is nothing to add
---to the buffer list, and the adapter's own `<CR>` -- expand-only on every
---backend here -- has no way back down a chain once it is open; this is that
---way back, via `adapter.collapse_node()`.
function M.open_badd_or_collapse()
  if not _adapter then return end
  local node = _adapter.get_current_node and _adapter.get_current_node()
  if node and node.type == "directory" then
    _adapter.collapse_node(node)
    return
  end
  M.open_badd()
end

-- ── Setup ─────────────────────────────────────────────────────────────────────

---@param config FiletreeOpenVariantsConfig
---@param adapter FiletreeAdapter
function M.setup(config, adapter)
  if not config.enabled then return end
  _cfg = vim.tbl_deep_extend("force", vim.deepcopy(DEFAULTS), config)
  _adapter = adapter

  bind.bind("open_variants", _cfg, {
    {
      name = "vsplit",
      field = "keymap_vsplit",
      rhs = M.open_vsplit,
      desc = "open in vertical split",
    },
    {
      name = "split",
      field = "keymap_split",
      rhs = M.open_split,
      desc = "open in horizontal split",
    },
    { name = "tabnew", field = "keymap_tabnew", rhs = M.open_tabnew, desc = "open in new tab" },
    {
      name = "badd",
      field = "keymap_badd",
      rhs = M.open_badd,
      desc = "add to buffer list (no focus switch)",
    },
    {
      name = "badd_alt",
      field = "keymap_badd_alt",
      rhs = M.open_badd_or_collapse,
      desc = "collapse directory, else add to buffer list (no focus switch)",
    },
  })
end

function M.teardown()
  _adapter = nil
end

return M
