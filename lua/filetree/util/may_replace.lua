---@module 'filetree.util.may_replace'

--- Whether `path` may be written again: `lib.nvim.fs.may_replace`, which first copies a file that does not decode
--- beside itself and says no whenever there is doubt. A lib.nvim without it copies nothing, so only a missing, empty
--- or decodable file may be written then; anything else stays as it is.
---@param path string
---@param decodes fun(raw: string): boolean  whether these bytes are a file of this kind
---@return boolean safe
---@return string|nil backup  # set when the file was broken: the file that now holds its bytes
---@return string|nil err  # set when it may not be written
return function(path, decodes)
  local found, may_replace_lib = pcall(require, "lib.nvim.fs.may_replace")
  if found then return may_replace_lib(path, decodes) end
  local uv = vim.uv or vim.loop
  local stat, stat_err, code = uv.fs_stat(path)
  if not stat then
    -- a link that leads nowhere answers ENOENT too
    local link, _, link_code = uv.fs_lstat(path)
    if code == "ENOENT" and not link and link_code == "ENOENT" then return true end
    return false, nil, tostring(stat_err)
  end
  if stat.type == "file" then
    local fh = io.open(path, "rb")
    if fh then
      local raw = fh:read("*a")
      fh:close()
      if raw and #raw >= stat.size then
        if raw == "" then return true end
        local ran, decoded = pcall(decodes, raw)
        if ran and decoded == true then return true end
      end
    end
  end
  return false, nil, "lib.nvim.fs.may_replace is missing, update lib.nvim"
end
