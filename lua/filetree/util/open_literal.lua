---@module 'filetree.util.open_literal'
--- Open, or write, a file by its real name: no character of the path is read as part of a command.
---
--- Not `"edit " .. fnameescape(path)`: a line break ends that command, and on Windows `:edit`
--- replaces a `$NAME` although it is escaped.
---
--- A path here is a real name; what a user typed goes through `lib.nvim.cross.fs.expand_path` first.
--- Errors are raised, as with `vim.cmd.edit`.

local M = {}

---How the refusal of a named pipe starts.
M.PIPE = "Not opened, it is a named pipe: "

---`path` as the argument of a command: absolute, so that its first character is no `+cmd` or `>>`.
---@param path string
---@return string
local function absolute(path)
  if path:match("^[/\\]") or path:match("^%a:[/\\]") or path:match("^%a[%w+.-]+://") then
    return path
  end
  return (vim.fn.getcwd():gsub("[/\\]$", "")) .. "/" .. path
end

---@param command table  For `nvim_cmd`, without the file.
---@param path string
local function run(command, path)
  command.args = { absolute(path) }
  command.magic = { file = false, bar = false }
  local ok, err = pcall(vim.api.nvim_cmd, command, {})
  if not ok then error(err, 0) end
end

---Whether `path` is a named pipe, and then it is said: Neovim would wait in the open until something writes to it, and
---with it every unsaved buffer. Asked ahead by whoever makes a window for the file first.
---@param path string
---@return boolean refused
function M.refuse_pipe(path)
  local stat = vim.uv.fs_stat(path)
  if not stat or stat.type ~= "fifo" then return false end
  require("filetree.util.notify").create("[filetree]").warn(M.PIPE .. path)
  return true
end

---@param path string  A named pipe is refused (an error).
---@param opts? { cmd?: "edit"|"split"|"vsplit"|"tabedit", mods?: table }
function M.open(path, opts)
  opts = opts or {}
  if M.refuse_pipe(path) then error(M.PIPE .. path, 0) end
  local has, lib = pcall(require, "lib.nvim.buffer.open_literal")
  if has then
    lib(path, opts)
  else -- a lib.nvim from before it had this
    run({ cmd = opts.cmd or "edit", mods = opts.mods }, path)
  end
end

---Open with a command from the configuration, which may have modifiers and a count
---(`"topleft vsplit"`, `"60vsplit"`).
---@param command string
---@param path string
function M.open_with(command, path)
  run(vim.api.nvim_parse_cmd(command, {}), path)
end

---`:write {path}` for the current buffer; like it, refuses to replace a file.
---@param path string
function M.write(path)
  run({ cmd = "write" }, path)
end

return M
