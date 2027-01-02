---@module 'filetree.native.fs.watch'
---@brief Watch the folders a tree shows and say which of them changed.
---@description
--- The own tree stays current by being told which folder changed, and reading exactly that one again.
--- This module owns the libuv handles for it, turns raw events into "these folders are dirty", and
--- keeps a folder that is being hammered from costing a read per event.
---
--- Key responsibilities:
--- - `watch(dir)`: reference-counted; one recursive handle per root on Windows and macOS, one handle
---   per folder elsewhere (libuv cannot watch recursively there). Elsewhere with the helper process
---   (`filetree.native.fs.helper`) one watch of the helper per root: a closed folder and a folder
---   made later are followed too. The helper leaves out `.git` and what an ignore file names (a
---   `node_modules` would use up the watches the system allows), so a folder below the root that is
---   watched here is named to it (`follow`) and followed whatever the rules say. A helper that ends leaves each of its watches to a libuv
---   handle on the same folder (and reports that folder, so that it is read again); the folders below
---   it are followed again when they are read again
--- - The helper takes no request while lib.nvim still checks the program (`--version`, once per
---   session). A watch asked then gets a libuv handle, which covers its folder alone, and goes over to
---   the helper as soon as that runs
--- - Group events by the folder whose listing changed, wait for a short quiet, tell the subscribers
---   and fire `User FiletreeFsChanged` (`data.dirs`)
--- - Quarantine: a folder with an event storm is reported once, after it went quiet
--- - Every handle is known: `count()`, `release(path)` for an operation that must not find the path
---   held, `stop_all()`; `state()` is all of it at once, for whoever wants to show it
---
--- Which folders matter (loaded, shown) is the subscriber's business: this module reports all of them.

local list = require("filetree.native.fs.list")

local uv = vim.uv

local M = {}

local sysname = uv.os_uname().sysname
--- libuv watches a directory tree with one handle on these systems only.
M.native_recursive = sysname == "Windows_NT" or sysname == "Darwin"

---@type string|nil  why the helper does not watch any more in this session (it could not watch a folder)
local helper_failed = nil

---Does the helper process watch here (a system without recursive handles, and a helper to use)?
---@return boolean
local function by_helper()
  return not M.native_recursive
    and helper_failed == nil
    and require("filetree.native.fs.helper").available()
end
M.by_helper = by_helper

-- `M.recursive`: is a folder below a watched one covered by that one's watch? Read live: with the
-- helper on a system without recursive handles it is true until the helper ends.
setmetatable(M, {
  __index = function(_, key)
    if key == "recursive" then return M.native_recursive or by_helper() end
  end,
})

---@class Filetree.Fs.Watch.Options
---@field debounce_ms integer  Quiet time before dirty folders are reported.
---@field storm integer  Events per second in one folder from which it is quarantined.
---@field quiet_ms integer  How long a quarantined folder has to be quiet before it is reported.

---@type Filetree.Fs.Watch.Options
local options = { debounce_ms = 100, storm = 200, quiet_ms = 2000 }

---@class Filetree.Fs.Watch.Entry
---@field handle? uv.uv_fs_event_t  A libuv handle, or:
---@field helper? integer  the generation of a watch of the helper process.
---@field refs integer
---@field error? string

---@type table<string, Filetree.Fs.Watch.Entry>  watched folder -> its handle
local watchers = {}
---@type table<string, integer>  folder closed by release() -> the references still held on it
local released = {}
---@type table<string, true>  folders on a libuv handle only because the helper was still being checked
local waiting = {}
---@type uv.uv_timer_t|nil  looks for the end of that check
local waiting_timer = nil
---@type table<string, table<string, true>>  folder the helper watches -> the folders below it named to the helper
local followed = {}
---@type table<integer, fun(dirs: string[])>
local subscribers = {}
local next_id = 1

---@type table<string, true>  folders whose listing changed since the last report
local dirty = {}
---@type table<string, { n: integer, since: integer, last: integer, held: boolean }>
local traffic = {}
---@type uv.uv_timer_t|nil
local timer = nil

M.stats = { events = 0, reports = 0, quarantined = 0 }

---The time in milliseconds, read from the clock. Not `uv.now()`: that is the time of the last turn of
---the loop, and after a long piece of work on the main thread it lies behind by as long as that took.
---A folder put on hold with such a stamp counted as quiet again at the next report.
---@return number
local function now_ms()
  return uv.hrtime() / 1e6
end

---@param opts? { debounce_ms?: integer, storm?: integer, quiet_ms?: integer }
function M.configure(opts)
  options = vim.tbl_extend("force", options, opts or {})
end

local arm

---Report what is dirty and not held back; folders that went quiet are let go first.
local function report()
  local now = now_ms()
  local held = false
  for dir, t in pairs(traffic) do
    if t.held then
      if now - t.last >= options.quiet_ms then
        t.held = false
        dirty[dir] = true
        traffic[dir] = nil
      else
        held = true
      end
    elseif now - t.last >= 1000 then
      traffic[dir] = nil
    end
  end
  local dirs = vim.tbl_keys(dirty)
  dirty = {}
  if #dirs > 0 then
    table.sort(dirs)
    M.stats.reports = M.stats.reports + 1
    -- for whoever wants to know that the disk changed without being a tree: `data.dirs`
    pcall(
      vim.api.nvim_exec_autocmds,
      "User",
      { pattern = "FiletreeFsChanged", data = { dirs = dirs } }
    )
    for _, fn in pairs(subscribers) do
      local ok, err = pcall(fn, dirs)
      if not ok then
        vim.notify(
          "[filetree.native] watch subscriber failed: " .. tostring(err),
          vim.log.levels.WARN
        )
      end
    end
  end
  -- a held folder needs another look even when no further event arrives
  if held then arm(options.quiet_ms) end
end

---@param ms integer
arm = function(ms)
  if not timer then timer = assert(uv.new_timer()) end
  timer:stop()
  timer:start(ms, 0, function()
    vim.schedule(report)
  end)
end

---One raw event: `filename` changed in the watched folder `watched` (a path relative to it, or nil
---when the system did not say). Exposed so that a storm can be fed in a spec.
---@param watched string
---@param filename? string
function M.on_event(watched, filename)
  local changed = watched
  if filename and filename ~= "" then
    -- the listing that changed is the one of the folder the entry lies in
    local full = list.norm(list.join(watched, (filename:gsub("\\", "/"))))
    changed = list.parent(full) or watched
  end
  M.on_changed(changed)
end

---One folder whose listing changed (what the helper process reports, and what `on_event` works out).
---@param changed string  Normalized.
function M.on_changed(changed)
  M.stats.events = M.stats.events + 1
  local now = now_ms()
  local t = traffic[changed]
  if not t or (not t.held and now - t.since >= 1000) then
    t = { n = 0, since = now, last = now, held = false }
    traffic[changed] = t
  end
  t.n, t.last = t.n + 1, now
  if t.held then return end
  if t.n > options.storm then
    t.held = true
    dirty[changed] = nil
    M.stats.quarantined = M.stats.quarantined + 1
    arm(options.quiet_ms)
    return
  end
  dirty[changed] = true
  arm(options.debounce_ms)
end

local open_handle

---@type table<integer, fun(dir: string)>  by subscriber: told when a watch stops covering what lies below its folder
local on_narrowed = {}

---A watch of the helper process on `dir` and below. Nil when the helper cannot take it.
---@param dir string
---@return Filetree.Fs.Watch.Entry|nil
local function open_helper(dir)
  local helper = require("filetree.native.fs.helper")
  ---@type Filetree.Fs.Watch.Entry
  local entry = { refs = 0 }
  -- the helper's watch is over: a libuv handle on the same folder from now on, and the folder is read
  -- again (what changed below it in the meantime would be missed otherwise)
  local function to_handle()
    entry.helper = nil
    if watchers[dir] ~= entry then return end
    followed[dir] = nil
    local fallback, err = open_handle(dir)
    if fallback then
      entry.handle = fallback.handle
    else
      entry.error = err
    end
    M.on_changed(dir)
    -- The watch below `dir` is gone with the helper: the handle that replaces it sees `dir` alone.
    -- Who follows folders below it is told, and watches the ones it has read one by one.
    for _, fn in pairs(on_narrowed) do
      pcall(fn, dir)
    end
  end
  local gen
  gen = helper.request("watch", dir, function(kind, payload)
    if kind == "changed" and type(payload) == "table" then
      for _, changed in ipairs(payload) do
        M.on_changed(list.norm(changed))
      end
    elseif kind == "watching" then
      -- A libuv handle watches from the call on; the helper only once it has read the request.
      -- What came or went in between is caught by reading the folder once more.
      M.on_changed(dir)
    elseif kind == "error" then
      -- It cannot watch this folder (on Linux: more folders below it than inotify allows). No more
      -- watches of the helper in this session: one handle per folder read, as without it.
      if not helper_failed then
        helper_failed = ("cannot watch %s: %s"):format(dir, tostring(payload))
        vim.schedule(function()
          vim.notify(
            ("[filetree] the helper process %s; folders are watched one by one again"):format(
              helper_failed
            ),
            vim.log.levels.WARN
          )
        end)
      end
      -- an answer comes after the request went out: `gen` is set
      helper.drop(gen --[[@as integer]], "unwatch")
      to_handle()
      return false
    elseif kind == "lost" then
      to_handle()
      return false
    end
    return true
  end)
  if not gen then return nil end
  entry.helper = gen
  -- a watch that was closed for an operation and is opened again: the helper's watch is a new one
  for below in pairs(followed[dir] or {}) do
    helper.tell(gen, "follow", below)
  end
  return entry
end

---Does the watch `entry` see what lies below its folder? A handle does where libuv watches
---recursively, a watch of the helper everywhere. Asked per watch: with the helper in use a folder can
---still be on a plain handle (opened while the program was checked).
---@param entry Filetree.Fs.Watch.Entry
---@return boolean
local function deep(entry)
  return M.native_recursive or entry.helper ~= nil
end

local function stop_waiting()
  waiting = {}
  if not waiting_timer then return end
  waiting_timer:stop()
  if not waiting_timer:is_closing() then waiting_timer:close() end
  waiting_timer = nil
end

---The check of the program is over: the folders that wait for it go over to the helper's watch.
local function take_over()
  local state = require("filetree.native.fs.helper").state()
  if state.checking then return end
  local dirs = vim.tbl_keys(waiting)
  stop_waiting()
  if not state.running or not by_helper() then return end
  -- outermost first: a folder below one the helper watches by then keeps its handle
  table.sort(dirs)
  for _, dir in ipairs(dirs) do
    local old = watchers[dir]
    local covered = false
    for watched, entry in pairs(watchers) do
      if watched ~= dir and entry.helper and list.inside(watched, dir) then covered = true end
    end
    if old and old.handle and not covered then
      local entry = open_helper(dir)
      if entry then
        entry.refs = old.refs
        watchers[dir] = entry
        pcall(old.handle.stop, old.handle)
        if not old.handle:is_closing() then pcall(old.handle.close, old.handle) end
      end
    end
  end
end

---@param dir string
local function wait_for_helper(dir)
  waiting[dir] = true
  if waiting_timer then return end
  waiting_timer = assert(uv.new_timer())
  waiting_timer:start(100, 100, function()
    vim.schedule(function()
      if waiting_timer then take_over() end
    end)
  end)
end

---@param dir string
---@return Filetree.Fs.Watch.Entry|nil entry
---@return string|nil err
local function open(dir)
  if by_helper() then
    local entry = open_helper(dir)
    if entry then return entry, nil end
    if require("filetree.native.fs.helper").state().checking then wait_for_helper(dir) end
  end
  -- no watch of the helper: nothing to name to it when this folder is opened again
  followed[dir] = nil
  return open_handle(dir)
end

---A libuv handle on `dir` (recursive where the system can).
---@param dir string
---@return Filetree.Fs.Watch.Entry|nil entry
---@return string|nil err
open_handle = function(dir)
  local handle, err = uv.new_fs_event()
  if not handle then return nil, tostring(err) end
  local ok, start_err = handle:start(
    dir,
    { recursive = M.native_recursive },
    function(event_err, filename, events)
      if event_err then
        local entry = watchers[dir]
        if entry then entry.error = tostring(event_err) end
        return
      end
      -- A listing changes when an entry comes, goes or is renamed. `change` alone is a file's
      -- content, or a folder's timestamp after something in it changed (which has its own event).
      if type(events) == "table" and events.change and not events.rename then return end
      M.on_event(dir, filename)
    end
  )
  if not ok or ok ~= 0 then
    if not handle:is_closing() then handle:close() end
    return nil, tostring(start_err or ok)
  end
  return { handle = handle, refs = 0 }, nil
end

---@param dir string
local function close(dir)
  local entry = watchers[dir]
  if not entry then return end
  watchers[dir] = nil
  -- closed for an operation: what was named to the helper is named again when it is opened again
  if not released[dir] then followed[dir] = nil end
  if entry.helper then
    require("filetree.native.fs.helper").drop(entry.helper, "unwatch")
    entry.helper = nil
  end
  local handle = entry.handle
  if not handle then return end
  pcall(handle.stop, handle)
  if not handle:is_closing() then pcall(handle.close, handle) end
end

---Watch a folder. On a system with recursive handles a folder below one that is watched already takes
---no handle of its own. Call it for every folder that is read, also where `recursive` is true: the
---helper's watch has to be told about a folder its ignore rules leave out.
---@param dir string  Normalized.
---@return fun() unwatch  Gives the reference back; the handle closes with the last one. Safe to call twice.
---@return string|nil err  Why the folder is not watched, when it is not.
function M.watch(dir)
  if M.recursive then
    for watched, above in pairs(watchers) do
      if watched ~= dir and deep(above) and list.inside(watched, dir) then
        if above.helper then
          -- The helper leaves out what an ignore file names. Somebody reads this folder: it is
          -- followed all the same (nothing when the helper watches it already).
          followed[watched] = followed[watched] or {}
          followed[watched][dir] = true
          require("filetree.native.fs.helper").tell(above.helper, "follow", dir)
        end
        return M.watch(watched)
      end
    end
  end
  local entry = watchers[dir] ---@type Filetree.Fs.Watch.Entry?
  if not entry then
    local err
    entry, err = open(dir)
    if not entry then
      return function() end, err
    end
    watchers[dir] = entry
  end
  entry.refs = entry.refs + 1
  local done = false
  return function()
    if done then return end
    done = true
    local current = watchers[dir]
    if current then
      current.refs = current.refs - 1
      if current.refs <= 0 then close(dir) end
    elseif released[dir] then
      -- closed for an operation: the reference is given back there, so resume() does not revive it
      released[dir] = released[dir] - 1
      if released[dir] <= 0 then
        released[dir] = nil
        followed[dir] = nil
      end
    end
  end,
    nil
end

---Be told which folders changed (normalized paths, sorted), a short quiet after the events.
---@param fn fun(dirs: string[])
---@param narrowed? fun(dir: string)  Called when the watch on `dir` stops covering what lies below it (the helper process ended): watch the folders you have read below it yourself.
---@return fun() unsubscribe
function M.subscribe(fn, narrowed)
  local id = next_id
  next_id = id + 1
  subscribers[id] = fn
  on_narrowed[id] = narrowed
  return function()
    subscribers[id] = nil
    on_narrowed[id] = nil
  end
end

---Is `dir` watched, by a handle of its own or by a recursive one above it? A cached listing of a
---folder that is not covered may be stale without anybody having been told.
---@param dir string  Normalized.
---@return boolean
function M.covers(dir)
  if watchers[dir] then return true end
  if M.recursive then
    for watched, entry in pairs(watchers) do
      if deep(entry) and list.inside(watched, dir) then return true end
    end
  end
  return false
end

---How many handles are open.
---@return integer
function M.count()
  return vim.tbl_count(watchers)
end

---The watched folders, sorted.
---@return string[]
function M.watched()
  local out = vim.tbl_keys(watchers)
  table.sort(out)
  return out
end

---What this module holds right now, as plain data (a copy: changing it changes nothing here).
---@return Filetree.Fs.WatchState
function M.state()
  local out = {
    recursive = M.recursive,
    by_helper = by_helper(),
    helper_failed = helper_failed,
    watchers = {},
    released = {},
    quarantined = {},
    changed = {},
    stats = vim.deepcopy(M.stats),
  }
  for dir, entry in pairs(watchers) do
    out.watchers[#out.watchers + 1] =
      { dir = dir, refs = entry.refs, error = entry.error, helper = entry.helper ~= nil or nil }
  end
  for dir, refs in pairs(released) do
    out.released[#out.released + 1] = { dir = dir, refs = refs }
  end
  for dir, t in pairs(traffic) do
    if t.held then out.quarantined[#out.quarantined + 1] = dir end
  end
  for dir in pairs(dirty) do
    out.changed[#out.changed + 1] = dir
  end
  local function by_dir(a, b)
    return a.dir < b.dir
  end
  table.sort(out.watchers, by_dir)
  table.sort(out.released, by_dir)
  table.sort(out.quarantined)
  table.sort(out.changed)
  return out
end

---Close every handle that holds `path` or something below it, for an operation that renames, moves or
---deletes it (an open handle on a folder keeps Windows from letting go of it).
---@param path string  Normalized.
---@return fun() resume  Opens the handles again, with the references they had; folders that are gone stay closed.
---@return integer count  Handles closed.
function M.release(path)
  local mine = {}
  for dir, entry in pairs(watchers) do
    if list.inside(path, dir) then
      mine[#mine + 1] = dir
      released[dir] = entry.refs
    end
  end
  for _, dir in ipairs(mine) do
    close(dir)
  end
  local count = #mine
  local function resume()
    for _, dir in ipairs(mine) do
      local refs = released[dir]
      released[dir] = nil
      if refs and refs > 0 and not watchers[dir] then
        local entry = open(dir)
        if entry then
          entry.refs = refs
          watchers[dir] = entry
        end
      elseif not watchers[dir] then
        -- not opened again (nobody holds it any more)
        followed[dir] = nil
      end
    end
    mine = {}
  end
  return resume, count
end

---Close every handle and forget what was pending, and that the helper could not watch. Subscribers stay.
function M.stop_all()
  for _, dir in ipairs(vim.tbl_keys(watchers)) do
    close(dir)
  end
  dirty, traffic, released, followed = {}, {}, {}, {}
  stop_waiting()
  helper_failed = nil
  if timer then
    timer:stop()
    if not timer:is_closing() then timer:close() end
    timer = nil
  end
end

return M
