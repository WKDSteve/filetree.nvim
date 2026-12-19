---@module 'filetree.util.lock_hint'
---@brief Says *who* blocks a move that failed with EBUSY.
---@description
--- A bare `EBUSY: resource busy or locked` is a dead end. This module adds what can be
--- measured without a manual run:
---
---   * the folder is (or contains) the working directory of this very Neovim: no process
---     list shows that, and no retry can outwait it, so the message says it outright;
---   * the processes holding the path, via the Windows Restart Manager
---     (`lib.nvim.cross.fs.lock.who`, name and PID). Without that API (not Windows) or
---     without an answer the message stays as it was.
---
--- `format` is pure (testable without Windows); `explain` does the lookup.

local M = {}

---Normalise for comparison: forward slashes, lower case (Windows), no trailing slash.
---@param p string
---@return string
local function norm(p)
  local s = tostring(p):gsub("\\", "/"):gsub("/+$", "")
  return s:lower()
end

---Whether `err` is the sharing-violation error this module explains.
---@param err any
---@return boolean
function M.is_busy(err)
  return type(err) == "string" and err:match("^EBUSY") ~= nil
end

---Whether `cwd` is `src` or lies below it.
---@param src string
---@param cwd string
---@return boolean
function M.cwd_inside(src, cwd)
  if not src or src == "" or not cwd or cwd == "" then return false end
  local s, c = norm(src), norm(cwd)
  return c == s or c:sub(1, #s + 1) == s .. "/"
end

---Build the message for a failed move.
---@param err string  libuv error of the move
---@param src string  the path that could not be moved
---@param opts? { cwd?: string, holders?: { pid: integer, name: string }[] }
---@return string
function M.format(err, src, opts)
  opts = opts or {}
  local msg = tostring(err)
  if not M.is_busy(err) then return msg end
  local parts = {}
  if opts.cwd and M.cwd_inside(src, opts.cwd) then
    parts[#parts + 1] = "it is the working directory of this Neovim (:cd elsewhere first)"
  end
  local holders = opts.holders or {}
  if #holders > 0 then
    local items = {}
    for _, h in ipairs(holders) do
      items[#items + 1] = ("%s (PID %s)"):format(h.name or "?", tostring(h.pid))
    end
    parts[#parts + 1] = "held by " .. table.concat(items, ", ")
  end
  if #parts == 0 then return msg end
  return msg .. " — " .. table.concat(parts, "; ")
end

---Explain a failed move. Calls `cb(message)` exactly once, immediately unless a holder
---lookup is needed (then once it answered, or after `timeout` ms).
---@param err string
---@param src string
---@param cb fun(message: string)
---@param opts? { timeout?: integer }
function M.explain(err, src, cb, opts)
  local cwd = vim.fn.getcwd()
  if not M.is_busy(err) then return cb(tostring(err)) end
  local ok, lock = pcall(require, "lib.nvim.cross.fs.lock")
  if not ok or not lock.supported() then return cb(M.format(err, src, { cwd = cwd })) end
  local done = false
  local function finish(holders)
    if done then return end
    done = true
    local okf, msg = pcall(M.format, err, src, { cwd = cwd, holders = holders })
    cb(okf and msg or tostring(err))
  end
  local started = pcall(lock.who, src, function(holders)
    finish(holders)
  end, { timeout = opts and opts.timeout or 5000 })
  if not started then finish(nil) end
end

return M
