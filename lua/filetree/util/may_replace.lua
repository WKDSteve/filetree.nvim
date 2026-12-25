---@module 'filetree.util.may_replace'

--- Whether `path` may be written again. A file that is there but does not decode is first copied beside itself
--- (`<path>.corrupt`, `.corrupt.2`, ...; `lib.nvim.fs.quarantine` never overwrites an earlier copy). When that
--- copy cannot be made, or the file cannot be read, the answer is no and the file stays as it is.
---@param path string
---@param decodes fun(raw: string): boolean  whether these bytes are a file of this kind
---@return boolean safe
---@return string|nil backup  # set when the file was broken: the file that now holds its bytes
---@return string|nil err  # set when it may not be written
return function(path, decodes)
  local uv = vim.uv or vim.loop
  local stat, stat_err, code = uv.fs_stat(path)
  if not stat then
    if code == "ENOENT" then return true end
    return false, nil, tostring(stat_err)
  end
  if stat.type ~= "file" then return false, nil, "not a file: " .. path end
  local fh, open_err = io.open(path, "rb")
  if not fh then return false, nil, tostring(open_err) end
  local raw, read_err = fh:read("*a")
  fh:close()
  if not raw then return false, nil, tostring(read_err) end
  if raw == "" or decodes(raw) then return true end
  local found, quarantine = pcall(require, "lib.nvim.fs.quarantine")
  if not found then return false, nil, "lib.nvim.fs.quarantine is missing, update lib.nvim" end
  local backup, ok, err = quarantine(path, raw)
  if not ok then return false, nil, tostring(err) end
  return true, backup
end
