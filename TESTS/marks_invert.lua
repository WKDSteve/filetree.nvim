---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- marks_invert.lua — headless tests for `marks.invert_visible` (neo-tree's
-- `invert_selection`, on `<leader>mi`) in `filetree.features.org.marks`.
--
-- Pins:
--   1. visible nodes flip: marked become unmarked, unmarked become marked;
--   2. the new marks are numbered in tree order behind the ones that stay;
--   3. a mark on a node that is not visible (collapsed folder) is kept;
--   4. the counts returned.
--
-- That `<leader>mi` is bound on a real native tree is pinned by TESTS/native_parity_spec.lua.
--
-- Usage (from the repo root):
--   nvim --clean --headless -u NONE -l TESTS/marks_invert.lua
--
-- Exit 0 = all passed, 1 = a check failed.

local this = debug.getinfo(1, "S").source:sub(2)
local root_dir = vim.fn.fnamemodify(this, ":p:h:h")
vim.opt.rtp:prepend(root_dir)

-- One ordered list, first hit wins: the environment overrides a sibling
-- checkout, which overrides lazy.nvim's copy.
local lib_candidates = {}
for _, env in ipairs({ "FILETREE_LIB_NVIM", "LIB_NVIM_PATH" }) do
  local v = vim.env[env]
  if v and v ~= "" then lib_candidates[#lib_candidates + 1] = v end
end
lib_candidates[#lib_candidates + 1] = vim.fn.fnamemodify(root_dir, ":h") .. "/lib.nvim"
lib_candidates[#lib_candidates + 1] = vim.fn.stdpath("data") .. "/lazy/lib.nvim"
for _, candidate in ipairs(lib_candidates) do
  if vim.fn.isdirectory(candidate .. "/lua/lib") == 1 then
    vim.opt.rtp:prepend(candidate)
    break
  end
end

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
local function same(name, got, want)
  check(
    name,
    vim.deep_equal(got, want),
    ("got %s want %s"):format(vim.inspect(got), vim.inspect(want))
  )
end

-- ── doubles ───────────────────────────────────────────────────────────────────

vim.notify = function() end
package.loaded["ui.kit"] = { viewer = function() end }
-- Keymaps are not under test; binding them needs a real tree buffer.
package.loaded["filetree.util.bind"] = { bind = function() end }

local TREE_BUF = vim.api.nvim_create_buf(false, true)
vim.api.nvim_set_current_buf(TREE_BUF)

-- Tree order: a folder first, then files. Deliberately NOT alphabetical by
-- full path for the files, so "tree"/"marked"/"sorted" are all distinguishable.
local NODES = {
  { path = "/proj/docs", type = "directory" },
  { path = "/proj/eins.md", type = "file" },
  { path = "/proj/beins.md", type = "file" },
  { path = "/proj/zeins.md", type = "file" },
  { path = "/proj/assets", type = "directory" },
}
for i, n in ipairs(NODES) do
  n.line_number = i
  n.name = vim.fn.fnamemodify(n.path, ":t")
end
vim.api.nvim_buf_set_lines(
  TREE_BUF,
  0,
  -1,
  false,
  vim.tbl_map(function(n)
    return n.name
  end, NODES)
)

local adapter = {
  name = "stub",
  is_open = function()
    return true, TREE_BUF
  end,
  get_visible_nodes = function()
    return NODES
  end,
  get_current_node = function()
    return NODES[1]
  end,
}

local function fresh_marks(cfg)
  package.loaded["filetree.features.org.marks"] = nil
  local M = require("filetree.features.org.marks")
  M.setup(vim.tbl_extend("force", { enabled = true, auto_clear_ms = 0 }, cfg or {}), adapter)
  return M
end

-- ── 1. flip ───────────────────────────────────────────────────────────────────

do
  print("\n-- invert_visible --")
  local M = fresh_marks()
  M.toggle("/proj/eins.md")
  M.toggle("/proj/assets")
  M.toggle("/hidden/in-collapsed.md")
  local marked, unmarked = M.invert_visible()
  same("counts: 3 newly marked, 2 unmarked", { marked, unmarked }, { 3, 2 })
  same("flipped, in tree order, the hidden mark kept in front", M.get_marked(), {
    "/hidden/in-collapsed.md",
    "/proj/docs",
    "/proj/beins.md",
    "/proj/zeins.md",
  })
  check("a previously marked node is unmarked", not M.is_marked("/proj/eins.md"))
  M.invert_visible()
  same("inverting twice restores the visible marks", M.get_marked(), {
    "/hidden/in-collapsed.md",
    "/proj/eins.md",
    "/proj/assets",
  })
  M.clear_all()
  local m2, u2 = M.invert_visible()
  same("with nothing marked every visible node is marked", { m2, u2, #M.get_marked() }, { 5, 0, 5 })
  M.teardown()
end

print(("\n%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
