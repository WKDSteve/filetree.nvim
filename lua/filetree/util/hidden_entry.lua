---@module 'filetree.util.hidden_entry'
---@brief Say no when the tree cursor is on an entry a sparse checkout leaves out.
---@description
--- Such an entry has no file, so `get_current_node()` answers nil. A feature that takes nil for "no
--- tree here" and goes on in the working directory would then create, paste or search in a folder
--- nobody pointed at. It asks here first.

local M = {}

---@param adapter FiletreeAdapter|nil
---@param opts? { in_tree?: boolean }  `in_tree`: only while the tree has the focus (elsewhere the caller goes by the editor buffer).
---@return boolean refused  The person was told why.
function M.refuse(adapter, opts)
  -- only the own tree shows them
  local name = adapter and adapter.hidden_at_cursor and adapter.hidden_at_cursor()
  if not name then return false end
  if opts and opts.in_tree and not require("filetree.util.buffer").is_tree_buffer() then
    return false
  end
  require("filetree.util.notify")
    .create("[filetree]")
    .warn(require("filetree.native.sparse").sentence(name))
  return true
end

return M
