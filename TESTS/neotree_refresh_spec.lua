-- neotree_refresh_spec.lua -- `adapter/neotree.lua` `M.refresh()` folds a burst of requests into one trailing refresh.
--
-- One user action can ask for several refreshes (a batch rename, a move, the file watcher on top of a fileop); each is a
-- full re-scan (~12 ms, 1 967 of them in 52 sessions). The first call of a burst runs at once, the calls inside the
-- window become ONE refresh when it ends. Against a stub of `neo-tree.sources.manager` (no neo-tree needed).
--
-- Usage: nvim --clean --headless -u NONE -l TESTS/neotree_refresh_spec.lua   (exit 1 = a check failed)

local this = debug.getinfo(1, "S").source:sub(2)
vim.opt.rtp:prepend(vim.fn.fnamemodify(this, ":p:h:h"))

local calls = {}
local states = {}
package.loaded["neo-tree.sources.manager"] = {
  refresh = function(source)
    calls[#calls + 1] = source
  end,
  _get_all_states = function()
    return states
  end,
}
local adapter = require("filetree.adapter.neotree")

local function check(cond, msg)
  if not cond then error("FAIL " .. msg, 0) end
end

---Let the window of a refresh (60 ms) run out. Counted in steps, not read off the clock: on a machine that
---holds the editor up, one `vim.wait(100)` is over before the timer that is due has had its turn.
local function window_over()
  for _ = 1, 15 do
    vim.wait(10)
  end
end

check(adapter.refresh() == true, "the first call of a burst refreshes at once and answers true")
check(#calls == 1 and calls[1] == "filesystem", "the first call reached the manager immediately")
for _ = 1, 5 do
  check(
    adapter.refresh() == true,
    "a call inside the window answers true (the refresh is on its way)"
  )
end
check(#calls == 1, "the burst has not refreshed again yet: " .. #calls)
check(
  vim.wait(1000, function()
    return #calls == 2
  end, 5),
  "the burst ends in ONE trailing refresh, not five: " .. #calls
)
vim.wait(150, function()
  return #calls > 2
end, 5)
check(#calls == 2, "and no more after it: " .. #calls)

-- a call after the window is a new burst
window_over()
adapter.refresh()
check(#calls == 3, "a call after the window runs at once again: " .. #calls)
window_over()

-- a refresh while the tree is on its way to a node it was asked to reveal: the scan of the refresh would overwrite the
-- folders the reveal has to open, so it waits until the reveal is drawn (neo-tree forgets the node then)
calls = {}
local tree = {
  name = "filesystem",
  tabid = vim.api.nvim_get_current_tabpage(),
  winid = vim.api.nvim_get_current_win(),
  position = { node_id = "/p/src/b.lua" },
}
states = { tree }
check(adapter.refresh() == true, "during a reveal the refresh is on its way")
vim.wait(200, function()
  return #calls > 0
end, 5)
check(#calls == 0, "... and does not overtake the reveal: " .. #calls)
tree.position.node_id = nil
check(
  vim.wait(1000, function()
    return #calls == 1
  end, 5),
  "... but runs once the reveal is drawn: " .. #calls
)
window_over()
check(#calls == 1, "... and only once: " .. #calls)

-- a tree of another tab, or one whose window is closed, holds nothing up
for _, other in ipairs({ { tabid = -1 }, { winid = 999999 }, { name = "buffers" } }) do
  states = { vim.tbl_extend("force", tree, { position = { node_id = "/p/x" } }, other) }
  calls = {}
  adapter.refresh()
  check(#calls == 1, "a reveal elsewhere does not delay the refresh: " .. vim.inspect(other))
  window_over()
end

-- a reveal that never ends does not cost the refresh
states = { vim.tbl_extend("force", tree, { position = { node_id = "/p/gone" } }) }
calls = {}
adapter.refresh()
check(
  vim.wait(20000, function()
    return #calls == 1
  end, 5),
  "a reveal that never ends lets the refresh through in the end"
)
print("neotree_refresh_spec: ok")
