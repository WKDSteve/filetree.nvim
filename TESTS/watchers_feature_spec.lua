-- TESTS/watchers_feature_spec.lua -- `file_watcher` and `watcher_quarantine`: what they leave behind.
--
--   nvim --clean --headless -u NONE -l TESTS/watchers_feature_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

-- ── vim.notify after a quarantine ─────────────────────────────────────────────

local quarantine = require("filetree.features.infra.watcher_quarantine")
quarantine.setup({ enabled = true }, t.adapter)
local before = vim.notify
quarantine.enter(60000)
local kept = vim.notify -- what a module loaded in that time would keep
quarantine.exit()
t.eq("the function of before is back", vim.notify == before, true)
local ok, err = pcall(kept, "still said")
t.eq("a reference kept from the quarantine still works", ok or err, true)
t.eq("... and says it", t.heard("still said"), true)
quarantine.enter(60000)
local own = function() end
vim.notify = own
quarantine.exit()
t.eq("a notification plugin that came meanwhile stays", vim.notify == own, true)
vim.notify = before

-- ── a folder that cannot be watched ───────────────────────────────────────────

local watcher = require("filetree.features.infra.file_watcher")
local real = vim.uv.new_fs_event
vim.uv.new_fs_event = function()
  return {
    start = function()
      return nil, "ENOSPC: no space left on device"
    end,
    stop = function() end,
    close = function() end,
  }
end
watcher.enter(t.work)
vim.uv.new_fs_event = real
t.eq("no watch: it says why", t.heard("ENOSPC"), true)
t.eq("... and not that it watches", { watcher.is_active(), t.heard("Watching:") }, { false, false })

t.finish("watchers_feature_spec")
