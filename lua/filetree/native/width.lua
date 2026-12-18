---@module 'filetree.native.width'
---@brief The three widths of a side tree and the order the key `e` cycles through them.
---@description
--- Pure: no window, no buffer. Step 1 is about 1/6 of the editor width, step 2 about 2/6, step 3 as
--- wide as the longest visible row needs, never wider than the editor leaves room for. The view keeps
--- the step (a tab has one view, so the step is per tab) and sets the window to `target(...)`.
---
--- Key responsibilities:
--- - `target(step, columns, content)`: the window width of a step
--- - `next_step(step)`: the step after `step` (1 -> 2 -> 3 -> 1)
--- - `step_of(width, columns, content)`: where a width stands now (the step it is closest to)

local M = {}

---Columns that stay for the editor when the tree takes the most it can (the separator and one column).
M.EDITOR_MIN = 2

---Number of steps of the cycle.
M.STEPS = 3

---@param columns integer  The editor width (`vim.o.columns`).
---@return integer
local function cap(columns)
  return math.max(1, columns - M.EDITOR_MIN)
end

---The window width of a step.
---@param step integer  1, 2 or 3.
---@param columns integer  The editor width.
---@param content integer  Columns the longest visible row needs (the text, the badges, the offset of the text).
---@return integer
function M.target(step, columns, content)
  local limit = cap(columns)
  if step == 1 then return math.min(limit, math.max(1, math.floor(columns / 6))) end
  if step == 2 then return math.min(limit, math.max(1, math.floor(columns / 3))) end
  -- the last step is never narrower than the one before it
  local second = math.min(limit, math.max(1, math.floor(columns / 3)))
  return math.min(limit, math.max(second, content))
end

---The step after `step`; anything that is no step (nil: never cycled) starts the cycle at 1.
---@param step integer|nil
---@return integer
function M.next_step(step)
  if type(step) ~= "number" or step < 1 or step >= M.STEPS then return 1 end
  return step + 1
end

return M
