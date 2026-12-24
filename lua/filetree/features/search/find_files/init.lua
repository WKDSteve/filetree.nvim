---@module 'filetree.features.search.find_files'
--- Fuzzy-find files within the tree root, then reveal the result.
---
--- Detects available fuzzy finders in order:
---   1. pickers.nvim   (WKDSteve/pickers.nvim; picks its own engine)
---   2. telescope.nvim  (nvim-telescope/telescope.nvim)
---   3. fzf-lua         (ibhagwan/fzf-lua)
---   4. mini.pick       (echasnovski/mini.pick)
---   5. vim.ui.select   (built-in fallback, uses vim.fn.glob)
---
--- The search root is (in priority order):
---   - The directory of the current tree node
---   - Whatever `filetree.util.root` resolves: cwd_mode's held root (lock /
---     project), else the project root, else vim.fn.getcwd()
---
--- After selection, the file is opened in the editor and optionally
--- revealed in the tree via adapter.reveal().
---
--- Keymaps (default): "f" inside tree buffer, "tf" forces pickers.nvim.
--- User command:      :FiletreeFindFiles

local notify = require("filetree.util.notify").create("[filetree.find_files]")

local ui_select = require("filetree.util.select")
local buffer = require("filetree.util.buffer")
local path_util = require("filetree.util.path")
local window = require("filetree.util.window")
local collect = require("lib.nvim.fs.collect_recursive")
local ignore = require("filetree.util.ignore")
local M = {}

-- Optional: shows a "scanning…" indicator for the builtin backend's
-- directory walk, which can take a while under a large root and has
-- no other feedback otherwise. No-op (returns nil) when lib.nvim isn't
-- installed — the scan still runs, just without the indicator.
local progress = require("filetree.util.progress")
local bind = require("filetree.util.bind")
---@internal
---@return table?
local function new_progress()
  return progress.create({ title = "[filetree.find_files]" })
end

---@type FiletreeFindFilesConfig
local DEFAULTS = {
  enabled = false,
  keymap_tree = "f",
  keymap_pickers = "tf",
  keymap_dirs = "<leader>fd",
  keymap_telescope = nil,
  keymap_global = nil,
  prefer = "auto", -- "auto"|"pickers"|"telescope"|"fzf-lua"|"mini.pick"|"builtin"
  reveal_on_open = true,
  hidden = false,
}

---@type FiletreeFindFilesConfig
local _cfg = vim.deepcopy(DEFAULTS)

---Option schema (see `filetree.config.schema`): exactly what
---`features.find_files` accepts. Keep it in step with the keys this module reads;
---`TESTS/config_schema.lua` fails when it drifts.
---@type FiletreeSchema
M.SCHEMA = {
  keymap_tree = "keymap",
  keymap_pickers = "keymap",
  keymap_dirs = "keymap",
  keymap_telescope = "keymap",
  keymap_global = "keymap",
  prefer = {
    "string",
    enum = { "auto", "pickers", "telescope", "fzf-lua", "mini.pick", "builtin" },
  },
  reveal_on_open = "boolean",
  hidden = "boolean",
}

---@type FiletreeAdapter?
local _adapter = nil

-- ── Root resolution ───────────────────────────────────────────────────────────

---@internal
---Resolve the search root: the given node's directory, or the project/cwd
---root via `filetree.util.root`.
---@param from_node FiletreeNode?
---@return string
local function get_root(from_node)
  if from_node then
    return from_node.type == "directory" and from_node.path
      or vim.fn.fnamemodify(from_node.path, ":h")
  end
  -- util.root asks cwd_mode's held root first, then falls back to the same
  -- project_root → getcwd() chain this used to spell out. Without that, a
  -- locked session searching from a buffer that belongs to another project
  -- would find files in that other project.
  return require("filetree.util.root").find()
end

-- ── Post-select action ────────────────────────────────────────────────────────

---@internal
---Reveal `path` in the tree when `reveal_on_open` is on.
---
---`reveal` is not an adapter member and never was -- the guard was always false,
---so `reveal_on_open` (on by default) revealed nothing. The capability is called
---`open_reveal`, and every backend in this repo implements it.
---@param path string
local function reveal(path)
  if _cfg.reveal_on_open and _adapter and type(_adapter.open_reveal) == "function" then
    vim.defer_fn(function()
      pcall(_adapter.open_reveal, path, 0)
    end, 50)
  end
end

---@internal
---Open the selected file and optionally reveal it in the tree.
---@param path string?
local function on_select(path)
  if not path or path == "" then return end
  if vim.fn.filereadable(path) == 0 then
    notify.warn("file not readable: " .. path)
    return
  end
  -- The picker gives the focus back to where it was opened from. From the tree that is the tree's own
  -- window, which takes no file (E1513), or would lose the tree to it.
  local tree_win = _adapter and _adapter.get_winid and _adapter.get_winid() or nil
  if tree_win and vim.api.nvim_get_current_win() == tree_win then
    local win = buffer.find_editor_win(tree_win) or window.open_editor_window(_adapter)
    if win then vim.api.nvim_set_current_win(win) end
  end
  require("filetree.util.open_literal").open(path)
  reveal(path)
end

-- ── Backends ──────────────────────────────────────────────────────────────────

---@internal
---Find files via pickers.nvim. Returns false when it is not installed.
---pickers.nvim opens the file itself, so only the reveal is left to do here.
---@param root string
---@return boolean handled
local function via_pickers(root)
  return require("filetree.util.pickers").files(root, nil, reveal)
end

---@internal
---Find files via telescope.nvim. Returns false when telescope isn't installed.
---@param root string
---@return boolean handled
local function via_telescope(root)
  local ok, tel = pcall(require, "telescope.builtin")
  if not ok then return false end
  tel.find_files({
    cwd = root,
    hidden = _cfg.hidden,
    attach_mappings = function(_, map_fn)
      local actions = require("telescope.actions")
      local state = require("telescope.actions.state")
      map_fn("i", "<CR>", function(prompt_bufnr)
        local sel = state.get_selected_entry()
        actions.close(prompt_bufnr)
        if sel then on_select(sel.path or (root .. "/" .. sel[1])) end
      end)
      return true
    end,
  })
  return true
end

---@internal
---Find files via fzf-lua. Returns false when fzf-lua isn't installed.
---@param root string
---@return boolean handled
local function via_fzflua(root)
  local ok, fzf = pcall(require, "fzf-lua")
  if not ok then return false end
  fzf.files({
    cwd = root,
    hidden = _cfg.hidden,
    actions = {
      ["default"] = function(selected)
        if selected and #selected > 0 then on_select(root .. "/" .. selected[1]) end
      end,
    },
  })
  return true
end

---@internal
---Find files via mini.pick. Returns false when mini.pick isn't installed.
---@param root string
---@return boolean handled
local function via_minipick(root)
  local ok, mp = pcall(require, "mini.pick")
  if not ok then return false end
  mp.builtin.files({ tool = "rg" }, {
    source = { cwd = root },
    mappings = {
      choose = function(item)
        if item then on_select(root .. "/" .. item) end
      end,
    },
  })
  return true
end

---@internal
---Find files via a directory walk + vim.ui.select (dependency-free fallback).
---@param root string
---@return boolean handled
local function via_builtin(root)
  local prog = new_progress()
  if prog then prog:update({ text = "scanning " .. root .. "…" }) end

  -- `root` is the name of a real folder and is walked as it is, never read as a pattern. Hidden
  -- folders are not entered; hidden files are listed with `_cfg.hidden`. Linked folders are.
  local ignored = ignore.predicate()
  local files = collect.files(root, {
    follow = true,
    ignore = function(abs, is_dir)
      local name = abs:match("[^/]+$") or abs
      if name:sub(1, 1) == "." and (is_dir or not _cfg.hidden) then return true end
      return ignored(name)
    end,
  })
  table.sort(files)
  -- limit to 10000 readable files
  local root_len = #root + 2
  local filtered = {}
  local total = #files
  for i, f in ipairs(files) do
    if vim.fn.filereadable(f) == 1 then
      filtered[#filtered + 1] = f
      if #filtered >= 10000 then break end
    end
    if prog and i % 500 == 0 then prog:update({ current = i, total = total }) end
  end

  if prog then prog:finish(string.format("%d file(s) found under %s", #filtered, root)) end

  if #filtered == 0 then
    notify.warn("No files found in: " .. root)
    return true
  end
  -- Relativize for display
  local display = {}
  for _, f in ipairs(filtered) do
    display[#display + 1] = f:sub(root_len)
  end
  ui_select(display, {
    prompt = "Find files: ",
    format_item = function(item)
      return item
    end,
  }, function(choice, idx)
    if choice and idx then on_select(filtered[idx]) end
  end)
  return true
end

-- ── Public API ────────────────────────────────────────────────────────────────

---Open the fuzzy finder rooted at `root` (or auto-detected if nil).
---@param root? string
function M.find(root)
  if not root and require("filetree.util.hidden_entry").refuse(_adapter, { in_tree = true }) then
    return
  end
  local node = _adapter and _adapter.get_current_node()
  root = root or get_root(node)

  local prefer = _cfg.prefer or "auto"
  if prefer == "pickers" then
    via_pickers(root)
    return
  end
  if prefer == "telescope" then
    via_telescope(root)
    return
  end
  if prefer == "fzf-lua" then
    via_fzflua(root)
    return
  end
  if prefer == "mini.pick" then
    via_minipick(root)
    return
  end
  if prefer == "builtin" then
    via_builtin(root)
    return
  end

  -- auto
  if
    not via_pickers(root)
    and not via_telescope(root)
    and not via_fzflua(root)
    and not via_minipick(root)
  then
    via_builtin(root)
  end
end

---Force pickers.nvim specifically, regardless of the configured `prefer` backend.
---@param root? string
function M.find_pickers(root)
  if not root and require("filetree.util.hidden_entry").refuse(_adapter, { in_tree = true }) then
    return
  end
  local node = _adapter and _adapter.get_current_node()
  root = root or get_root(node)
  if not via_pickers(root) then notify.warn("pickers.nvim not available") end
end

---Force telescope specifically, regardless of the configured `prefer` backend.
---@param root? string
function M.find_telescope(root)
  if not root and require("filetree.util.hidden_entry").refuse(_adapter, { in_tree = true }) then
    return
  end
  local node = _adapter and _adapter.get_current_node()
  root = root or get_root(node)
  if not via_telescope(root) then notify.warn("telescope.nvim not available") end
end

-- ── Directories ───────────────────────────────────────────────────────────────

---Every directory below `root` (root-relative, "/"-separated, sorted), without the
---ignored subtrees (`.git`, `node_modules`, ...) and, unless `hidden`, without dot
---directories. At most `limit` of them.
---@param root string
---@param hidden boolean
---@param limit integer
---@return string[] dirs
---@return boolean truncated
function M.collect_dirs(root, hidden, limit)
  local ignored = ignore.predicate()
  local dirs = {}
  local truncated = false
  local open = { "" } -- folders still to read, root-relative with a trailing slash; nearest first
  local at = 1
  while open[at] and not truncated do
    local above = open[at]
    at = at + 1
    for name, kind in path_util.entries(root .. "/" .. above) do
      if kind == "directory" and not ignored(name) and (hidden or name:sub(1, 1) ~= ".") then
        if #dirs >= limit then
          truncated = true
          break
        end
        dirs[#dirs + 1] = above .. name
        open[#open + 1] = above .. name .. "/"
      end
    end
  end
  table.sort(dirs)
  return dirs, truncated
end

---Pick a directory below the search root (neo-tree's `fuzzy_finder_directory`) and
---reveal it in the tree. The list is shown through the selection prompt (`ui.kit`), the
---same one every other prompt of the tree uses.
---@param root? string
function M.find_dirs(root)
  if not root and require("filetree.util.hidden_entry").refuse(_adapter, { in_tree = true }) then
    return
  end
  local node = _adapter and _adapter.get_current_node()
  root = root or get_root(node)
  local dirs, truncated = M.collect_dirs(root, _cfg.hidden == true, 10000)
  if #dirs == 0 then
    notify.warn("No directories found in: " .. root)
    return
  end
  if truncated then notify.warn("Only the first 10000 directories are listed") end
  ui_select(dirs, { prompt = "Find directory: ", relative = "editor" }, function(choice)
    if not choice then return end
    local path = root:gsub("[/\\]+$", "") .. "/" .. choice
    if vim.fn.isdirectory(path) == 0 then
      notify.warn("directory is gone: " .. path)
      return
    end
    if _adapter and type(_adapter.open_reveal) == "function" then
      pcall(_adapter.open_reveal, path, 0)
    end
  end)
end

-- ── Setup ─────────────────────────────────────────────────────────────────────

---@param config FiletreeFindFilesConfig
---@param adapter FiletreeAdapter
function M.setup(config, adapter)
  if not config.enabled then return end
  _cfg = vim.tbl_deep_extend("force", vim.deepcopy(DEFAULTS), config)
  _adapter = adapter

  -- Keymap inside tree
  bind.bind("find_files", _cfg, {
    { name = "find", field = "keymap_tree", rhs = M.find, desc = "find files from current node" },
    {
      name = "find_pickers",
      field = "keymap_pickers",
      rhs = M.find_pickers,
      desc = "find files via pickers.nvim specifically",
    },
    {
      name = "find_dirs",
      field = "keymap_dirs",
      rhs = M.find_dirs,
      desc = "find a directory and reveal it",
    },
    {
      name = "find_telescope",
      field = "keymap_telescope",
      rhs = M.find_telescope,
      desc = "find files via telescope specifically",
    },
  })

  -- Optional global keymap: this one is not tree-local, so it is its own
  -- surface rather than a fourth entry above.
  bind.bind("find_files/global", _cfg, {
    { name = "find", field = "keymap_global", rhs = M.find, desc = "find files" },
  }, "global")
end

function M.teardown()
  _adapter = nil
  if _cfg.keymap_global then pcall(vim.keymap.del, "n", _cfg.keymap_global) end
end

return M
