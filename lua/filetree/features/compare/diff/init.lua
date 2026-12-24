---@module 'filetree.features.compare.diff'
--- Side-by-side file diff triggered from the tree.
---
--- Two workflows:
---   1. Mark two files via the marks feature, then call M.diff_marked().
---   2. Call M.stage(path) on a first file, then M.diff_current() on a second.
---
--- Uses Neovim's built-in :diffthis. Files open in vertical splits by default.

local notify = require("filetree.util.notify").create("[filetree.diff]")
local bind = require("filetree.util.bind")

local M = {}

---@type FiletreeDiffConfig
local DEFAULTS = {
  enabled = false,
  split = "vsplit",
  keymap = "D",
}

---@type FiletreeDiffConfig
local _cfg = vim.deepcopy(DEFAULTS)

---Option schema (see `filetree.config.schema`): exactly what
---`features.diff` accepts. Keep it in step with the keys this module reads;
---`TESTS/config_schema.lua` fails when it drifts.
---@type FiletreeSchema
M.SCHEMA = {
  keymap = "keymap",
  split = "string", -- any split command: "vsplit", "split", "topleft vsplit", ...
}

---@type FiletreeAdapter?
local _adapter = nil

---@type string?  first file staged for diffing
local _staged = nil

-- ── Helpers ───────────────────────────────────────────────────────────────────

---@internal
---@param path_a string
---@param path_b string
---@return boolean ok
local function open_diff(path_a, path_b)
  if vim.fn.filereadable(path_a) == 0 then
    notify.error("not readable: " .. path_a)
    return false
  end
  if vim.fn.filereadable(path_b) == 0 then
    notify.error("not readable: " .. path_b)
    return false
  end

  -- Close existing diff windows
  vim.cmd("diffoff!")

  local split = _cfg.split or "vsplit"
  local open_with = require("filetree.util.open_literal").open_with
  open_with(split, path_a)
  vim.cmd("diffthis")

  open_with(split, path_b)
  vim.cmd("diffthis")

  vim.cmd("wincmd =") -- equalize window sizes
  return true
end

-- ── Public API ────────────────────────────────────────────────────────────────

---Stage a file as the first half of a diff.
---@param path string
function M.stage(path)
  if vim.fn.filereadable(path) == 0 then
    notify.warn("not a readable file: " .. path)
    return
  end
  _staged = path
  notify.info("Staged for diff: " .. vim.fn.fnamemodify(path, ":t"))
end

---Return the currently staged path.
---@return string?
function M.staged()
  return _staged
end

---Clear the staged file.
function M.clear_stage()
  _staged = nil
  notify.info("Diff stage cleared")
end

---Diff the staged file against `path`.
---@param path string
---@return boolean ok
function M.diff(path)
  if not _staged then
    notify.warn("No file staged. Call M.stage(path) first or use M.diff_marked().")
    return false
  end
  local ok = open_diff(_staged, path)
  if ok then _staged = nil end
  return ok
end

---Stage or diff the current node depending on whether a file is already staged.
---First call: stages the current node.
---Second call: diffs staged file against the current node.
function M.stage_or_diff_current()
  if not _adapter then return end
  local node = _adapter.get_current_node()
  if not node or node.type ~= "file" then
    notify.warn("cursor is not on a file")
    return
  end
  if not _staged then
    M.stage(node.path)
  else
    M.diff(node.path)
  end
end

---Diff the two marked files (requires marks feature with exactly 2 marks).
---@return boolean ok
function M.diff_marked()
  local ok_marks, marks = require("filetree.features").load("marks")
  if not ok_marks or not marks then
    notify.error("marks feature not loaded")
    return false
  end
  local marked = marks.get_marked()
  if #marked ~= 2 then
    notify.warn(string.format("Need exactly 2 marked files to diff (have %d)", #marked))
    return false
  end
  local ok = open_diff(marked[1], marked[2])
  if ok then marks.clear_all() end
  return ok
end

---Close all diff windows and turn off diff mode.
function M.close()
  vim.cmd("diffoff!")
  _staged = nil
end

-- ── Setup ─────────────────────────────────────────────────────────────────────

---@param config FiletreeDiffConfig
---@param adapter FiletreeAdapter
function M.setup(config, adapter)
  if not config.enabled then return end
  _cfg = vim.tbl_deep_extend("force", vim.deepcopy(DEFAULTS), config)
  _adapter = adapter

  bind.bind("diff", _cfg, {
    {
      name = "stage_or_diff",
      field = "keymap",
      rhs = M.stage_or_diff_current,
      desc = "stage/diff current file",
    },
  })
end

function M.teardown()
  _staged = nil
  _adapter = nil
end

return M
