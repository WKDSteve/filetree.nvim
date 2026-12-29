---@module 'filetree.util.glob'
--- Is a text a glob pattern? Neovim 0.12 raises on one that is none (`a/{b`); 0.11 takes it and matches
--- something else, so there the brackets are counted here.

local M = {}

---Does every `{` and `[` of the pattern have its end, and the other way round? A character after a
---backslash and what stands between `[` and `]` counts for nothing.
---@param pattern string
---@return boolean
local function closed(pattern)
  local open, i = 0, 1
  while i <= #pattern do
    local char = pattern:sub(i, i)
    if char == "\\" then
      if i == #pattern then return false end
      i = i + 1
    elseif char == "[" then
      local stop = pattern:find("]", i + 1, true)
      if not stop then return false end
      i = stop
    elseif char == "]" then
      return false
    elseif char == "{" then
      open = open + 1
    elseif char == "}" then
      open = open - 1
      if open < 0 then return false end
    end
    i = i + 1
  end
  return open == 0
end

---@param pattern string
---@return boolean
function M.is_valid(pattern)
  if not pcall(vim.glob.to_lpeg, pattern) then return false end
  local strict = not pcall(vim.glob.to_lpeg, "{")
  return strict or closed(pattern)
end

return M
