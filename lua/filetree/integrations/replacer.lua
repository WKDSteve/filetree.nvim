---@module 'filetree.integrations.replacer'
---@brief Read the trees again after a `:Replace` run of replacer.nvim wrote files.
---@description
--- replacer.nvim rewrites files without writing a buffer and without touching the tree, so a tree that
--- shows sizes, modification times or git marks would keep showing the old ones. It says when a run is
--- over: `User ReplacerDone` with `{ reason, applied, files, spots, old, new }` (`applied` is true when
--- a spot was written). This listens for that name and nothing else: no `require` of replacer.nvim, and
--- without it the event never fires, so a filetree.nvim alone stays as it was.
---
--- The answer is `lib.nvim.explorer.reload_all()`: every tree that signed in (the own one, and the
--- backend's through its adapter) reads itself again. A burst of runs is one reload, at the end of the
--- tick, and the reload never runs inside the event.

local M = {}

local GROUP = "filetree_replacer_done"

---true while a reload waits for the end of the tick.
local pending = false

---Read every tree again at the end of the tick, once for however many runs ended before it.
function M.reload()
  if pending then return end
  pending = true
  vim.schedule(function()
    pending = false
    local ok, explorer = pcall(require, "lib.nvim.explorer")
    if ok and type(explorer.reload_all) == "function" then pcall(explorer.reload_all) end
  end)
end

---Listen to `User ReplacerDone`. Safe to call again (setup runs more than once).
function M.register()
  pending = false
  local group = vim.api.nvim_create_augroup(GROUP, { clear = true })
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "ReplacerDone",
    desc = "[filetree] Read the trees again after a replacer.nvim run wrote files",
    callback = function(ev)
      local data = type(ev.data) == "table" and ev.data or {}
      if data.applied then M.reload() end
    end,
  })
end

---Stop listening.
function M.unregister()
  pending = false
  pcall(vim.api.nvim_del_augroup_by_name, GROUP)
end

return M
