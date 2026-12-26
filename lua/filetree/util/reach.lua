---@module 'filetree.util.reach'
--- Do something with a file only once its folder answers.
---
--- A handler that looks at the entered file (`filereadable`, the walk for the project root) stands still for good
--- when the folder is on a network drive that is gone, and with it every `:q` and window switch that enters such a
--- buffer. Here the folder is asked first, in a thread of `util.dir_reader`: a folder that answers in time costs
--- one round trip and the handler runs at once, as before. Otherwise the handler is kept and runs when the answer
--- comes; until then what it shows stays as it was.

local dir_reader = require("filetree.util.dir_reader")

local M = {}

--- How long the caller is held for the answer. Only the first time for a folder that does not answer.
M.BUDGET_MS = 200

---@class FiletreeReachJob
---@field owner string
---@field fn fun()

---@type table<string, FiletreeReachJob[]>  folder that has not answered -> what waits for it
local waiting = {}
---@type table<string, true>  folders that answered since the event loop had its last turn
local answered = {}

---@param path string
---@return string
local function folder_of(path)
  return (path:gsub("[/\\][^/\\]*$", "/"))
end

---Keep `fn`; a newer one of the same owner takes its place.
---@param list FiletreeReachJob[]
local function keep(list, owner, fn)
  for i = #list, 1, -1 do
    if list[i].owner == owner then table.remove(list, i) end
  end
  list[#list + 1] = { owner = owner, fn = fn }
end

---Run `fn` now when the folder of `path` answers, else once it does. What is kept may be out of date by then:
---`fn` checks for itself whether it still applies.
---@param owner string  Only the newest `fn` of an owner waits for a folder.
---@param path string   Absolute path of a file.
---@param fn fun()
function M.run(owner, path, fn)
  local dir = folder_of(path)
  if answered[dir] then return fn() end
  if waiting[dir] then return keep(waiting[dir], owner, fn) end

  local list, done, late = {}, false, false
  waiting[dir] = list
  dir_reader.touch(dir, function()
    done = true
    if not late then return end
    vim.schedule(function()
      waiting[dir] = nil
      for _, job in ipairs(list) do
        local ok, err = xpcall(job.fn, debug.traceback)
        if not ok then vim.notify(err, vim.log.levels.ERROR) end
      end
    end)
  end)
  -- `fast_only`: nothing that was scheduled runs in the middle of the caller
  vim.wait(M.BUDGET_MS, function()
    return done
  end, 1, true)
  if not done then
    -- unanswered: the budget is spent, or Ctrl-C ended the wait
    late = true
    return keep(list, owner, fn)
  end
  waiting[dir] = nil
  -- good until the loop turns: the handlers of one event ask one after the other
  if next(answered) == nil then vim.schedule(function()
    answered = {}
  end) end
  answered[dir] = true
  return fn()
end

---Whether a handler for buffer `buf` has to ask first: a buffer of a file with an absolute name.
---@param buf integer
---@return string? path
function M.file_of(buf)
  if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" then return nil end
  local name = vim.api.nvim_buf_get_name(buf)
  if name:find("^/") or name:find("^%a:[/\\]") or name:find("^\\\\") then return name end
  return nil
end

return M
