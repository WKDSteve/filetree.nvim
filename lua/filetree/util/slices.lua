---@module 'filetree.util.slices'
---@brief A long loop on the main loop, in pieces: the editor takes input and draws between them.
---@description
---   require("filetree.util.slices").run(20, function(tick)
---     for _, item in ipairs(items) do
---       tick()          -- before each unit of work; may hand the editor back
---       handle(item)
---     end
---   end)
---
--- The next piece starts from a timer. A chain of `vim.schedule` would not do: Neovim runs what such
--- a callback schedules before it looks at the keyboard again, so the whole chain is one long block.
---
--- A job that is not finished when Neovim ends is finished then, in one piece: a paste or a reference
--- update is not left half done by `:qa`.

local au = require("filetree.util.autocmd")

local M = {}

---How long one piece may take (ms) before the next unit of work waits for the next one.
M.BUDGET_MS = 30

---@type integer?
local turn

---`vim.uv.hrtime` of the first call since the editor last took a timer: the common start of the jobs
---that go on one after the other in one go.
---@return integer
local function turn_start()
  if not turn then
    turn = vim.uv.hrtime()
    vim.defer_fn(function()
      turn = nil
    end, 0)
  end
  return turn
end

---Run `fn` as such a job. The first `free` units never wait: a job of up to that many is over when
---`run` returns, as a plain loop would be. An error in the first piece is raised to the caller.
---@param free integer
---@param fn fun(tick: fun())
---@param opts? { finally?: fun(), since?: integer, shared?: boolean, drain?: boolean }  `shared`:
---  one of many such jobs (the answers of several searches), which share the time of one piece when
---  they come in one go. `drain = false`: not finished
---  before Neovim ends (a job that only reads). `finally`: called once when `fn` is over, also
---  when it raised. `since`: `vim.uv.hrtime` when the caller's own work began, for a job of more than
---  `free` units; when that work has used up a piece already, the job starts in the next one.
function M.run(free, fn, opts)
  opts = opts or {}
  local finally = opts.finally
  local co = coroutine.create(fn)
  local units, started, draining = 0, 0, false
  ---@type integer?
  local leave

  local function tick()
    units = units + 1
    -- only LuaJIT can yield through a `pcall` between `tick` and the job (PUC Lua cannot)
    if draining or units <= free or not jit then return end
    if vim.uv.hrtime() - started >= M.BUDGET_MS * 1e6 then coroutine.yield() end
  end

  local resume

  ---Have the job go on from a timer, and finish it before Neovim ends.
  local function later()
    if opts.drain == false then return vim.defer_fn(resume, 0) end
    leave = leave
      or au.create("VimLeavePre", function()
        leave = nil
        draining = true
        resume()
      end, {
        group = au.group("filetree_slices", false),
        desc = "[filetree] Finish a paste or a reference update before Neovim ends",
      })
    vim.defer_fn(resume, 0)
  end

  resume = function()
    if coroutine.status(co) ~= "suspended" then return end
    started = opts.shared and turn_start() or vim.uv.hrtime()
    local ok, err = coroutine.resume(co, tick)
    local over = coroutine.status(co) == "dead"
    if over then
      if leave then pcall(vim.api.nvim_del_autocmd, leave) end
      if finally then finally() end
    end
    if not ok then error(debug.traceback(co, err), 0) end
    if not over then later() end
  end

  local since = opts.shared and turn_start() or opts.since
  if since and jit and vim.uv.hrtime() - since >= M.BUDGET_MS * 1e6 then return later() end
  resume()
end

return M
