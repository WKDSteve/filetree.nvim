---@module 'filetree.util.workspace_edit'
---@brief Apply a workspace edit of a language server, and say what came of it.
---@description
--- `vim.lsp.util.apply_workspace_edit` raises in the middle of an edit, with the files before it already
--- changed, and it skips a document that is newer than the edit without an error. `apply` answers with the
--- error and with the files that are changed by now, so that the caller can tell the user.

local buffer = require("filetree.util.buffer")
local uris = require("lib.nvim.uri")
local path = require("filetree.util.path")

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
local function normalized(edit)
  edit = without_null(edit)
  for _, change in ipairs(edit.documentChanges or {}) do
    local document = change.textDocument
    if document and not document.version then document.version = 0 end
  end
  return edit
end

---@param edit table
---@return string[]  Every path the edit names, once.
local function paths_of(edit)
  local seen, out = {}, {}
  local function add(uri)
    if type(uri) ~= "string" then return end
    local ok, p = pcall(uris.to_fname, uri)
    if not ok then return end
    p = path.slashify(p)
    if not seen[p] then
      seen[p] = true
      out[#out + 1] = p
    end
  end
  for _, change in ipairs(edit.documentChanges or {}) do
    add(vim.tbl_get(change, "textDocument", "uri"))
    add(change.uri)
    add(change.oldUri)
    add(change.newUri)
  end
  for uri in pairs(edit.changes or {}) do
    add(uri)
  end
  table.sort(out)
  return out
end

---@param p string
---@param find fun(p: string): integer  `buffer.finder()`
---@return { disk: string, tick: integer?, modified: boolean }
local function state_of(p, find)
  local stat = vim.uv.fs_lstat(p)
  local buf = find(p)
  local loaded = buf ~= -1 and vim.api.nvim_buf_is_loaded(buf)
  return {
    disk = stat and ("%d:%d:%d.%d"):format(stat.ino, stat.size, stat.mtime.sec, stat.mtime.nsec)
      or "",
    tick = loaded and vim.api.nvim_buf_get_changedtick(buf) or nil,
    modified = loaded and vim.bo[buf].modified,
  }
end

---Neovim leaves out the first document when its buffer is newer than the edit, with no more than a
---`print`: that is a failure as well.
---@param edit table
---@return string?
local function outdated(edit)
  local document = vim.tbl_get(edit, "documentChanges", 1, "textDocument")
  if not document or document.version <= 0 then return nil end
  local file = uris.to_fname(document.uri)
  local buf = buffer.find_by_path(file)
  if buf ~= -1 and vim.lsp.util.buf_versions[buf] > document.version then
    return path.relative(file) .. " was changed after the server had read it"
  end
end

---Apply `edit`. What is applied before an error stays applied.
---@param edit table  A `WorkspaceEdit`, as the server sent it; it is not changed.
---@param encoding string  The position encoding of the server.
---@return string? err  Why (a part of) the edit is not applied; nil when all of it is.
---@return string[] changed  The files it has changed, on disk or in a buffer that is not saved.
function M.apply(edit, encoding)
  local readable, plain = pcall(normalized, edit)
  if not readable then return tostring(plain), {} end
  local paths = paths_of(plain)
  local find = buffer.finder()
  local before = vim.tbl_map(function(p)
    return state_of(p, find)
  end, paths)

  local checked, err = pcall(outdated, plain)
  if checked and not err then
    local ok, raised = pcall(vim.lsp.util.apply_workspace_edit, plain, encoding)
    if not ok then err = tostring(raised) end
  end

  local changed = {}
  find = buffer.finder() -- the edit has made buffers
  for i, p in ipairs(paths) do
    local was, is = before[i], state_of(p, find)
    -- a buffer the edit has only loaded is not changed
    local edited = is.tick ~= nil and is.modified and is.tick ~= was.tick
    if is.disk ~= was.disk or edited then changed[#changed + 1] = p end
  end
  return err, changed
end

return M
