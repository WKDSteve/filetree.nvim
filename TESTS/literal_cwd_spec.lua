-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/literal_cwd_spec.lua -- a folder that is really called `$FT_LITERAL_CWD` while a variable of that name is
-- set: cwd_sync, cwd_mode and tree_traverse hand it to lib.nvim's `fs.chdir` as it is. That one is a stand-in
-- here: whether the cwd then really gets there is its own matter (`:cd` replaces the name, even when escaped).
--
--   nvim --clean --headless -u NONE -l TESTS/literal_cwd_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
local LIT = "$FT_LITERAL_CWD"
vim.env.FT_LITERAL_CWD = "val"

local went, refuse = {}, false
package.loaded["lib.nvim.fs.chdir"] = function(dir)
  went[#went + 1] = (vim.fs.normalize(dir, { expand_env = false }):gsub("/$", ""))
  if refuse then return false, "chdir: no" end
  return true
end

t.put(LIT .. "/proj/a.md", { "" })
t.put("val/proj/a.md", { "" })
local proj = t.path(LIT .. "/proj")
local shown
t.adapter.get_root_path = function()
  return shown
end
t.adapter.set_root = function(dir)
  shown = dir
end

-- ── cwd_sync, with the root of a provider ─────────────────────────────────────
require("filetree.roots").register("spec", function(file)
  return vim.startswith(vim.fs.normalize(file, { expand_env = false }), proj) and proj or nil
end)
local cwd_sync = require("filetree.features.nav.cwd_sync")
cwd_sync.setup({ enabled = true, debounce_ms = 1, reveal = false }, t.adapter)
vim.api.nvim_set_current_buf(vim.fn.bufadd(proj .. "/a.md"))
vim.api.nvim_exec_autocmds("BufEnter", {})
vim.wait(2000, function()
  return #went > 0
end, 5)
t.eq("cwd_sync goes to the folder of that name", went, { proj })
cwd_sync.teardown()

-- ── tree_traverse ─────────────────────────────────────────────────────────────
local traverse = require("filetree.features.nav.tree_traverse")
traverse.setup(
  { enabled = true, sync_cwd = true, keymap_up = false, keymap_down = false },
  t.adapter
)
went = {}
t.at(LIT .. "/proj")
traverse.down()
t.eq("into a folder: tree and cwd", { shown, went }, { proj, { proj } })
t.eq("... and it is said", t.heard("cwd → " .. proj), true)
went = {}
traverse.up()
t.eq("up again: tree and cwd", { shown, went }, { t.path(LIT), { t.path(LIT) } })
went, refuse, t.said = {}, true, {}
traverse.down()
t.eq("a cwd that could not be changed is not reported as changed", {
  t.heard("cwd →"),
  t.heard("chdir: no"),
}, { false, true })
refuse = false

-- ── cwd_mode ──────────────────────────────────────────────────────────────────
local mode = require("filetree.features.nav.cwd_mode")
mode.setup({ enabled = true, persist = false, indicator = { enabled = false } }, t.adapter)
mode.set_mode("manual")
went = {}
mode.notify_manual_root(proj)
t.eq("cwd_mode goes to the folder of that name", went[1], proj)
mode.teardown()

vim.env.FT_LITERAL_CWD = nil
t.finish("literal_cwd_spec")
