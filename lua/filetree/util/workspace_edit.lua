---@module 'filetree.util.workspace_edit'
---@brief Workspace edits of a language server, as every Neovim can apply them.

local M = {}

---`value` without the JSON nulls (`vim.NIL`) in it.
---@param value any
---@return any
local function without_null(value)
  if type(value) ~= "table" then return value end
  local out = {}
  for k, v in pairs(value) do
    if v ~= vim.NIL then out[k] = without_null(v) end
  end
  return out
end

---The edit as every Neovim reads it. "No version" is `null` or left out: 0.11 raises on the one
---(`vim.NIL`), 0.12 on the other. 0 stands for it in both.
---@param edit table
---@return table
function M.normalized(edit)
  edit = without_null(edit)
  for _, change in ipairs(edit.documentChanges or {}) do
    local document = change.textDocument
    if document and not document.version then document.version = 0 end
  end
  return edit
end

return M
