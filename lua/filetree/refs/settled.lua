---@module 'filetree.refs.settled'
--- References are searched under the project root of a file. In a slow folder (a large one on a
--- network path) that root is not known at once, and `project_root.find` answers with a stand-in: the
--- file's own folder. Searched there, the references from the rest of the project would be missed
--- without a word. What rewrites references therefore waits here until the root is certain.

local ftpath = require("filetree.util.path")
local notify = require("filetree.util.notify").create("[filetree.refs]")

local M = {}

---`M.run` for folders that were asked about themselves: the root is searched from each of them,
---not from the folder above.
---@param dirs string[]
---@param cb fun(known: boolean)
---@param waiting? string  Said when the answer does not come at once, so that nobody wonders.
function M.run_dirs(dirs, cb, waiting)
  local cfg = require("filetree.refs").config()
  if #dirs == 0 or (cfg.scan and cfg.scan.root == "cwd") then return cb(true) end
  local ok, project_root = require("filetree.features").load("project_root")
  if not ok or not project_root or type(project_root.settle) ~= "function" then return cb(true) end
  local answered = false
  project_root.settle(dirs, function(known)
    answered = true
    cb(known)
  end)
  if waiting and not answered then notify.info(waiting) end
end

---Run `cb(true)` once the search root of every one of `paths` is certain: at once unless a folder is
---slow. `cb(false)`: the folder has not answered within the limit of `project_root.settle`.
---@param paths string[]
---@param cb fun(known: boolean)
---@param waiting? string  Said when the answer does not come at once, so that nobody wonders.
function M.run(paths, cb, waiting)
  -- `resolve_root` asks for the folder a path lies in
  M.run_dirs(vim.tbl_map(ftpath.parent, paths), cb, waiting)
end

---@param path string
---@return string?
local function kind(path)
  local stat = vim.uv.fs_lstat(path)
  return stat and stat.type
end

---`refs.prefetch` that starts once the root is certain. The caller moves or renames only inside
---`await`, so nothing happens before the search has seen the whole project. When it stays unknown, or
---one of `paths` is gone by the time the answer comes, `cb` is never called: a message says so, and
---`cancelled` is called instead. `await` asks once more, so the person can simply try again.
---@param paths string[]
---@param opts? { op?: "rename"|"move"|"delete"|"copy", mode?: "ask"|"auto"|"off", root?: string }
---@return { await: fun(cb: fun(result: FiletreeRefScanResult), cancelled?: fun(why: string)) }
function M.prefetch(paths, opts)
  opts = opts or {}
  local refs = require("filetree.refs")
  if opts.root or not refs.active(opts.op or "move", opts.mode) then
    return refs.prefetch(paths, opts)
  end

  local kinds = vim.tbl_map(kind, paths)
  local handle
  local asking = false
  ---@type { cb: fun(result: FiletreeRefScanResult), cancelled?: fun(why: string) }[]
  local waiters = {}

  ---@param why string
  local function cancel(why)
    local all = waiters
    waiters = {}
    if #all > 0 then notify.warn(why) end
    for _, waiter in ipairs(all) do
      if waiter.cancelled then waiter.cancelled(why) end
    end
  end

  ---@return string? why  nil: every one of `paths` is still what it was.
  local function gone()
    for i, path in ipairs(paths) do
      if kind(path) ~= kinds[i] then
        return "Cancelled, nothing was changed: gone in the meantime: " .. ftpath.relative(path)
      end
    end
  end

  ---@param waiter { cb: fun(result: FiletreeRefScanResult), cancelled?: fun(why: string) }
  local function await_scan(waiter)
    handle.await(function(result)
      -- asked twice while it waited: the first one has moved the files by now
      local why = gone()
      if not why then return waiter.cb(result) end
      notify.warn(why)
      if waiter.cancelled then waiter.cancelled(why) end
    end)
  end

  local function start()
    asking = true
    M.run(paths, function(known)
      asking = false
      if not known then
        return cancel(
          "Cancelled, nothing was changed: a folder of this project does not answer. Try again later"
        )
      end
      if #waiters > 0 then
        local why = gone()
        if why then return cancel(why) end
      end
      handle = refs.prefetch(paths, opts)
      local all = waiters
      waiters = {}
      for _, waiter in ipairs(all) do
        await_scan(waiter)
      end
    end)
  end
  start()
  if handle then return handle end

  return {
    await = function(cb, cancelled)
      local waiter = { cb = cb, cancelled = cancelled }
      if handle then return await_scan(waiter) end
      waiters[#waiters + 1] = waiter
      if not asking then start() end
      if not handle and #waiters == 1 then
        notify.info("A folder of this project answers slowly: it goes on once the project is known")
      end
    end,
  }
end

return M
