---@module 'filetree.util.dir_reader'
---@brief Ask a folder something without tying Neovim's end to its answer.
---@description
--- A libuv request with a callback (`uv.fs_scandir(dir, cb)`) runs in libuv's thread pool, and one that
--- has started cannot be cancelled. When Neovim ends it runs its event loop until every request has
--- come back, after `VimLeave`, so nothing can step in there. A folder that never answers (a network
--- drive that is gone) then keeps the process alive for good.
---
--- The requests here run in threads of their own (`uv.new_thread`). The loop only watches the pipe the
--- answer comes through, and stops that without waiting; the thread ends with the process.
---
--- The pipe itself stays open until then. A thread that answers while Neovim ends would otherwise write
--- into a closed one, and SIGPIPE, which Neovim does not ignore any more by then, would be its exit code.
---
--- - `scandir(dir, cb)`: the entries of a folder, as `uv.fs_scandir` lists them
--- - `answers(paths, ms)`: which of these paths the system says anything about in time
---
--- A thread is started for the first request and kept for the next one. As many as libuv's pool has
--- run at once, the rest wait their turn.

local uv = vim.uv

local M = {}

--- Threads that list folders at the same time (the size of libuv's own pool).
M.MAX_THREADS = 4

---@class FiletreeDirReaderEntry
---@field name string
---@field type string  As `uv.fs_scandir_next` gives it ("file", "directory", "link", "unknown" ...).

---@class FiletreeDirReaderJob
---@field dir string
---@field cb fun(err?: string, body?: string)

---@class FiletreeDirReaderWorker
---@field thread? uv.luv_thread_t
---@field listen fun()        Wait for an answer. Only while one is due: an idle thread keeps no handle active.
---@field quiet fun()
---@field ask_fd integer      The questions.
---@field job? FiletreeDirReaderJob  The one in hand; nil: idle.
---@field chunks string[]     What has come of its answer.

---@type FiletreeDirReaderWorker[]
local workers = {}
---@type FiletreeDirReaderJob[]
local queue = {}
--- The system gave no thread or no pipe: it is not asked again.
local refused = false
-- asked here: a callback of libuv may not call Vimscript functions
local is_windows = vim.fn.has("win32") == 1

--- What a thread asks the system. Handed to it as bytecode, so nothing from outside is visible in here.
--- The answer is `+\0` and `<type>/<name>\0` for each entry, or `-<error>\0`.
---@internal
---@param path string
---@return string
function M._list(path)
  local handle, err = vim.uv.fs_scandir(path)
  if not handle then return "-" .. tostring(err) .. "\0" end
  local out = { "+\0" }
  while true do
    local name, kind = vim.uv.fs_scandir_next(handle)
    if not name then break end
    out[#out + 1] = (kind or "unknown") .. "/" .. name .. "\0"
  end
  return table.concat(out)
end

---@internal
---@param path string
function M._touch(path)
  vim.uv.fs_stat(path)
end

--- What a thread runs, in a Lua state of its own. It reads `<path>\0` and writes the answer of `list`
--- and one more `\0`. Nothing in an answer is empty or holds a `\0`, so two of them are the end.
---@param code string  `M._list` as bytecode.
---@param ask_fd integer
---@param answer_fd integer
local function serve(code, ask_fd, answer_fd)
  local uv = vim.uv -- luacheck: ignore 431
  local list = assert(loadstring(code))
  while true do
    local ask = ""
    repeat
      local chunk = uv.fs_read(ask_fd, 8192)
      if not chunk or chunk == "" then return end
      ask = ask .. chunk
    until ask:sub(-1) == "\0"
    local ok, said = pcall(list, ask:sub(1, -2))
    if not ok then said = "-" .. tostring(said):gsub("%z", "") .. "\0" end
    said = said .. "\0"
    while said ~= "" do
      local written = uv.fs_write(answer_fd, said)
      if not written then return end
      said = said:sub(written + 1)
    end
  end
end

---@param worker FiletreeDirReaderWorker
---@param job FiletreeDirReaderJob
local function give(worker, job)
  worker.job = job
  worker.chunks = {}
  -- An idle thread has read everything before this, so a path always fits into the pipe.
  worker.listen()
  uv.fs_write(worker.ask_fd, job.dir .. "\0")
end

---The answer is complete: the next question goes out before the callback runs, which may ask more.
---@param worker FiletreeDirReaderWorker
---@param err? string
---@param body? string
local function finish(worker, err, body)
  local job = worker.job
  worker.job = nil
  worker.chunks = {}
  local nxt = table.remove(queue, 1)
  if nxt then
    give(worker, nxt)
  else
    worker.quiet()
  end
  if job then job.cb(err, body) end
end

---@param worker FiletreeDirReaderWorker
---@param data string
local function receive(worker, data)
  local chunks = worker.chunks
  chunks[#chunks + 1] = data
  -- the two bytes of the end may come in two pieces
  local tail = #data > 1 and data:sub(-2) or (chunks[#chunks - 1] or ""):sub(-1) .. data
  if tail ~= "\0\0" then return end
  local said = table.concat(chunks)
  if said:sub(1, 1) == "+" then
    finish(worker, nil, said:sub(3, -2))
  else
    finish(worker, said:sub(2, -3), nil)
  end
end

---Have the loop watch `fd` for `worker`, without handing it over: Neovim closes what the loop owns.
---@param worker FiletreeDirReaderWorker
---@param fd integer
---@return boolean watched
local function watch(worker, fd)
  if is_windows then
    -- libuv polls only sockets there. The pipe is the loop's then; Windows knows no SIGPIPE.
    local pipe = uv.new_pipe(false)
    if not pipe or not pipe:open(fd) then return false end
    worker.listen = function()
      pipe:read_start(function(err, data)
        if data then
          receive(worker, data)
        elseif err then
          finish(worker, tostring(err), nil)
        end
      end)
    end
    worker.quiet = function()
      pipe:read_stop()
    end
    return true
  end
  local poll = uv.new_poll(fd)
  if not poll then return false end
  worker.listen = function()
    poll:start("r", function()
      while true do
        local data = uv.fs_read(fd, 65536) -- nil: that was all for now
        if not data or data == "" then return end
        receive(worker, data)
      end
    end)
  end
  worker.quiet = function()
    poll:stop()
  end
  return true
end

---@return FiletreeDirReaderWorker|nil  nil: the system gives no thread or no pipe.
local function start()
  local asks = uv.pipe({ nonblock = false }, { nonblock = false })
  local answers = uv.pipe({ nonblock = true }, { nonblock = false })
  if not asks or not answers then return nil end
  ---@type FiletreeDirReaderWorker
  local worker = { ask_fd = asks.write, chunks = {}, listen = nil, quiet = nil }
  if not watch(worker, answers.read) then return nil end
  local ok, thread = pcall(uv.new_thread, serve, string.dump(M._list), asks.read, answers.write)
  if not ok or not thread then return nil end
  worker.thread = thread
  workers[#workers + 1] = worker
  return worker
end

---@param job FiletreeDirReaderJob
---@return boolean taken
local function submit(job)
  for _, worker in ipairs(workers) do
    if not worker.job then
      give(worker, job)
      return true
    end
  end
  if #workers < M.MAX_THREADS and not refused then
    local worker = start()
    refused = worker == nil
    if worker then
      give(worker, job)
      return true
    end
  end
  if #workers == 0 then return false end
  queue[#queue + 1] = job
  return true
end

---List a folder without blocking, and without holding up Neovim's end. `cb` runs once, where a callback
---of libuv runs (a fast event), never before this returns.
---@param dir string
---@param cb fun(err?: string, entries?: FiletreeDirReaderEntry[])  In the order of `uv.fs_scandir`.
---@return boolean taken  false: refused, `cb` is not called.
function M.scandir(dir, cb)
  local taken = submit({
    dir = dir,
    cb = function(err, body)
      if not body then return cb(err, nil) end
      local entries = {}
      for kind, name in body:gmatch("([^/%z]+)/([^%z]+)%z") do
        entries[#entries + 1] = { name = name, type = kind }
      end
      cb(nil, entries)
    end,
  })
  if taken then return true end
  -- No thread to be had: read all the same, in libuv's pool.
  return uv.fs_scandir(dir, function(err, handle)
    if not handle then return cb(err or ("cannot read " .. dir), nil) end
    local entries = {}
    while true do
      local name, kind = uv.fs_scandir_next(handle)
      if not name then break end
      entries[#entries + 1] = { name = name, type = kind or "unknown" }
    end
    cb(nil, entries)
  end) ~= nil
end

--- What the threads of `answers` work with. Held by the registry and not by this module, so that it is
--- there for as long as the process: a thread may write its answer at any time, also after a reload.
---@type table[]
local kept = debug.getregistry()["filetree.dir_reader"] or {}
debug.getregistry()["filetree.dir_reader"] = kept

--- How long one thread may take for all the paths before each one left gets a thread of its own.
local TOGETHER_MS = 30

---Which of `paths` the system says something about within `ms`, all of them together (that there is no
---such file is an answer, too). For the moment Neovim ends: a plain `uv.fs_stat` would wait for good.
---
---The event loop stands still meanwhile, on purpose: in `vim.wait` a timer that is due would still put
---work on the main loop, Neovim does that work after `VimLeave`, and it may look at the very folder.
---
---The threads answer in memory they share with this one, a byte for each path. A pipe would not do: on
---Windows reading an empty one waits for a writer, `nonblock` or not. Every call has memory of its own,
---so an answer that comes too late reaches nobody.
---@param paths string[]
---@param ms integer
---@return table<string, boolean> answered  true for each path that answered.
function M.answers(paths, ms)
  local answered = {} ---@type table<string, boolean>
  local names = {} ---@type string[]
  for _, path in ipairs(paths) do
    if path == "" then
      answered[path] = true -- no path, nothing to wait for
    elseif answered[path] == nil then
      answered[path] = false
      names[#names + 1] = path
    end
  end
  if #names == 0 then return answered end

  local has_ffi, ffi = pcall(require, "ffi")
  local said, address
  if has_ffi then
    said = ffi.new("uint8_t[?]", #names + 1) -- zeroed; [0] stays unused
    kept[#kept + 1] = said
    -- a number holds it: no system gives a process addresses beyond 2^53
    address = tonumber(ffi.cast("uintptr_t", said))
  end

  ---Ask about the paths from number `first` on, one after the other, in a thread.
  ---@param first integer
  ---@param last integer
  ---@return boolean started
  local function ask(first, last)
    local ok, thread = pcall(uv.new_thread, function(code, list, number, at)
      local shared = require("ffi").cast("uint8_t *", at)
      for name in list:gmatch("[^%z]+") do
        pcall(loadstring(code), name)
        shared[number] = 1
        number = number + 1
      end
    end, string.dump(M._touch), table.concat(names, "\0", first, last), first, address)
    if ok and thread then kept[#kept + 1] = thread end
    return ok and thread ~= nil
  end

  -- Without a thread, or without ffi (a Neovim built with PUC Lua), there is no telling. Then everything
  -- counts as answered: calling it silent would lose the session at every exit, not only at the one with
  -- a drive that is gone.
  if not has_ffi or not ask(1, #names) then
    for _, name in ipairs(names) do
      answered[name] = true
    end
    return answered
  end
  local started = uv.hrtime()
  local together = true
  while true do
    local open = 0
    for number, name in ipairs(names) do
      answered[name] = said[number] == 1
      if not answered[name] then open = open + 1 end
    end
    local passed = (uv.hrtime() - started) / 1e6
    if open == 0 or passed >= ms then return answered end
    if together and passed >= TOGETHER_MS then
      -- one that is silent holds up those behind it
      together = false
      for number, name in ipairs(names) do
        if not answered[name] then ask(number, number) end
      end
    end
    uv.sleep(1)
  end
end

return M
