---@module 'filetree.native.sparse.show'
---@brief Look at a file a sparse checkout leaves out: its text in HEAD, in a buffer that cannot be saved.
---@description
--- The blob is read with `git cat-file blob`: as it is stored, without a filter, without `textconv`,
--- and nothing is written to the work tree. Not every blob is a text to look at: what is binary, too
--- large, a link or a submodule is said in one line instead.
---
--- The buffer has a name of its own (`filetree-hidden://<path>`), so that it is never the buffer of the
--- file, also not after the file was checked out. `buftype=nofile` keeps `:w` and `:w!` out, and the
--- write events of the buffer are answered here: `:w! <path>` or `:saveas` would put the text of HEAD
--- where git thinks nothing is.

local git = require("filetree.native.sparse.git")
local list = require("filetree.native.fs.list")
local notify = require("filetree.util.notify").create("[filetree.sparse]")
local one_line = require("filetree.util.one_line")

local api = vim.api

local M = {}

M.SCHEME = "filetree-hidden://"

--- Counts the requests: only the last one opens a buffer.
local request = 0

---@param buf integer
---@param path string  Where the file would be.
local function never_written(buf, path)
  api.nvim_create_autocmd({ "BufWriteCmd", "FileWriteCmd", "FileAppendCmd" }, {
    group = api.nvim_create_augroup("filetree_native_sparse_" .. buf, { clear = true }),
    buffer = buf,
    desc = "[filetree] The text of a file that is not checked out is not written anywhere",
    callback = function()
      notify.warn(
        ("not written: this is %s as it is in HEAD, the file is not checked out. Yank the text to use it elsewhere"):format(
          one_line(path)
        )
      )
    end,
  })
end

---Neovim's `iconv` puts a "?" for what it cannot read and does not say so.
---@param text string
---@return boolean
local function is_utf8(text)
  local tail = "[\128-\191]"
  local left = text
    :gsub("[\240-\244]" .. tail:rep(3), "")
    :gsub("[\224-\239]" .. tail:rep(2), "")
    :gsub("[\194-\223]" .. tail, "")
  return not left:find("[\128-\255]")
end

---The text of a blob as buffer lines.
---@param blob string
---@return string[] lines
---@return "unix"|"dos" format
local function lines_of(blob)
  blob = blob:gsub("^\239\187\191", "")
  -- as 'fileencodings' does for a file: what is no UTF-8 is read as latin1
  if not is_utf8(blob) then blob = vim.iconv(blob, "latin1", "utf-8") or blob end
  local lines = vim.split(blob, "\n", { plain = true })
  if #lines > 1 and lines[#lines] == "" then lines[#lines] = nil end
  local dos = blob:find("\n", 1, true) ~= nil
  for _, line in ipairs(lines) do
    if line:sub(-1) ~= "\r" then dos = false end
  end
  if dos then
    for i, line in ipairs(lines) do
      lines[i] = line:sub(1, -2)
    end
  end
  return lines, dos and "dos" or "unix"
end

---@param path string
---@param blob string
---@return integer buf
local function fill(path, blob)
  local name = M.SCHEME .. path
  local buf
  for _, known in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_get_name(known) == name then buf = known end
  end
  if not buf then
    buf = api.nvim_create_buf(true, true)
    api.nvim_buf_set_name(buf, name)
  end
  local bo = vim.bo[buf]
  bo.buftype, bo.swapfile, bo.undofile, bo.modeline = "nofile", false, false, false
  bo.bufhidden = "hide"
  -- the window it is in is one a file may be opened in
  vim.b[buf].filetree_hidden = path
  local lines, format = lines_of(blob)
  bo.readonly, bo.modifiable = false, true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  bo.fileformat = format
  bo.modified, bo.modifiable, bo.readonly = false, false, true
  never_written(buf, path)
  local filetype = vim.filetype.match({ filename = path, contents = lines })
  if filetype and bo.filetype ~= filetype then bo.filetype = filetype end
  return buf
end

---@param bytes integer
---@return string
local function size_text(bytes)
  if bytes < 1024 then return bytes .. " bytes" end
  if bytes < 1024 * 1024 then return ("%.1f KB"):format(bytes / 1024) end
  return ("%.1f MB"):format(bytes / 1024 / 1024)
end

---Show a hidden file. In the background; `show` is called with the buffer when there is a text.
---@param entry Filetree.Sparse.Entry
---@param show fun(buf: integer)
function M.open(entry, show)
  request = request + 1
  local mine = request
  local name = one_line(entry.rel)
  local max = (tonumber(require("filetree.native.sparse").options().max_kb) or 1024) * 1024
  ---@param text string
  local function say(text)
    notify.info(name .. " " .. text)
  end
  git.run(
    entry.top,
    { "ls-tree", "-z", "-l", "--full-tree", "HEAD", "--", entry.rel },
    nil,
    function(res)
      if mine ~= request then return end
      if not res.ok then return notify.warn(("%s: %s"):format(name, one_line(res.stderr))) end
      local mode, kind, object, size = res.stdout:match("^(%d+) (%a+) (%x+)%s+(%S+)\t")
      if not mode then return say("is not in HEAD yet: it was added and not committed") end
      if kind == "commit" then
        return say(("is a submodule, at commit %s"):format(object:sub(1, 12)))
      end
      if kind ~= "blob" then return say("is a folder in HEAD") end
      if (tonumber(size) or 0) > max then
        return say(
          ("has %s and is not shown (native.sparse_checkout.max_kb = %d)"):format(
            size_text(tonumber(size) or 0),
            max / 1024
          )
        )
      end
      git.run(entry.top, { "cat-file", "blob", object }, nil, function(blob)
        if mine ~= request then return end
        if not blob.ok then
          -- a partial clone has the names and not every content; nothing is fetched for a look
          return notify.warn(("%s cannot be read: %s"):format(name, one_line(blob.stderr)))
        end
        local text = blob.stdout
        if mode == "120000" then return say("is a symbolic link to " .. one_line(text)) end
        if text:sub(1, 8000):find("\0", 1, true) then
          return say(("is binary (%s) and is not shown"):format(size_text(#text)))
        end
        show(fill(list.join(entry.top, entry.rel), text))
        if text:sub(1, 200):find("^version https://git%-lfs") then
          local real = tonumber(text:match("\nsize (%d+)"))
          say(
            ("is in Git LFS: this is the pointer, the content%s is not in the repository"):format(
              real and (" (" .. size_text(real) .. ")") or ""
            )
          )
        end
      end)
    end
  )
end

return M
