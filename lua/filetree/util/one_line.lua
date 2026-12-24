---@module 'filetree.util.one_line'
---@brief A path as one line of a buffer.
---@description
--- A file name may hold a line break (Linux and macOS allow it), a buffer line may not:
--- `nvim_buf_set_lines` raises and the whole list stays closed because of one name. Shown as `?`, one
--- byte for one byte, as the tree itself draws it (`filetree.native.render.line`).

---@param text string
---@return string
return function(text)
  return (text:gsub("[%z\1-\31\127]", "?"))
end
