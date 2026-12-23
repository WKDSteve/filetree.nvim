-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/replacer_event_spec.lua -- `User ReplacerDone` (replacer.nvim, a `:Replace` run is over): the
-- trees are read again when a run wrote files, once for a burst, never for a run that wrote nothing.
-- The event is fired by hand: the listener only knows its name, replacer.nvim need not be installed.
--
--   nvim --clean --headless -u NONE -l TESTS/replacer_event_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local T = dofile(here .. "/native_drive.lua")({
  name = "replacer_event_spec",
  setup = { native = { watch = false } },
  features = { file_watcher = { enabled = false }, git_status = { enabled = true } },
})
local eq, ok = T.eq, T.ok
local view = T.adapter.get_state()

local refreshes = 0
local real_refresh = view.refresh
view.refresh = function(self, ...)
  refreshes = refreshes + 1
  return real_refresh(self, ...)
end

---@param data table|nil
local function replacer_done(data)
  vim.api.nvim_exec_autocmds("User", { pattern = "ReplacerDone", data = data })
end

local applied = { reason = "applied", applied = true, files = 2, spots = 3, old = "a", new = "b" }

refreshes = 0
replacer_done(applied)
eq("the tree is not read inside the event", refreshes, 0)
T.settle(100)
eq("... but once at the end of the tick", refreshes, 1)

refreshes = 0
for _ = 1, 20 do
  replacer_done(applied)
end
T.settle(100)
eq("twenty runs in one tick read the tree once", refreshes, 1)

refreshes = 0
replacer_done({ reason = "cancelled", applied = false, files = 0, spots = 0, old = "a", new = "b" })
T.settle(100)
eq("a run that wrote nothing reads nothing", refreshes, 0)

refreshes = 0
ok("an event without data does not raise", pcall(replacer_done, nil))
T.settle(100)
eq("... and reads nothing", refreshes, 0)

local descs = {}
for _, au in ipairs(vim.api.nvim_get_autocmds({ event = "User", pattern = "ReplacerDone" })) do
  descs[#descs + 1] = au.desc or ""
end
ok(
  "git status listens too",
  vim.tbl_contains(descs, "[filetree] Re-query git status after a replacer.nvim run wrote files")
)

-- setup runs more than once: still one listener per cause, not one more each time
require("filetree.integrations.replacer").register()
require("filetree.integrations.replacer").register()
local reads = 0
for _, au in ipairs(vim.api.nvim_get_autocmds({ event = "User", pattern = "ReplacerDone" })) do
  if (au.desc or ""):find("Read the trees again", 1, true) then reads = reads + 1 end
end
eq("registering again leaves one listener", reads, 1)

require("filetree.integrations.replacer").unregister()
refreshes = 0
replacer_done(applied)
T.settle(100)
eq("after unregister the event is not heard", refreshes, 0)

T.finish()
