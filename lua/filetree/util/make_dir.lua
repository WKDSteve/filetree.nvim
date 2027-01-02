---@module 'filetree.util.make_dir'
--- Make a folder, with every missing one above it, and answer what went wrong instead of raising it: `mkdir()` throws
--- (E739: no permission, a file on the way), and out of the callback of a prompt that is a Lua traceback.

---@param dir string  Absolute path.
---@return boolean ok  Also when the folder is there already.
---@return string? why
return function(dir)
  local ok, made = pcall(vim.fn.mkdir, dir, "p")
  if ok and made ~= 0 then return true, nil end
  if ok then return false, "it could not be created" end
  return false, (tostring(made):gsub("^Vim:E%d+: ", ""))
end
