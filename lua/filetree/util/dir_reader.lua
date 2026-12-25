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
--- - `ask(paths, cb)`: go on once the system says something about all of these paths, for an event that
---   looks at a file and must not freeze the editor
--- - `ask_each(paths, cb)`: the same for many that do not depend on each other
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
---@field text string  What the thread is asked; no `\0\0` in it.
---@field cb fun(err?: string, body?: string)

---@class FiletreeDirReaderAsk: FiletreeDirReaderJob
---@field steps string[]           The folders above the paths too, outermost first: `text` in pieces.
---@field cbs fun()[]
---@field behind FiletreeDirReaderAsk[]  Wait for the folder this one waits for.
---@field since integer            When a thread got it (`uv.hrtime`).

---@class FiletreeDirReaderWorker
---@field thread? uv.luv_thread_t
---@field listen fun()        Wait for an answer. Only while one is due: an idle thread keeps no handle active.
---@field quiet fun()
---@field ask_fd integer      The questions.
---@field job? FiletreeDirReaderJob  The one in hand; nil: idle.
---@field chunks string[]     What has come of its answer.
---@field done fun()          Called when it is idle again.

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

--- One `+\0` for each path, as soon as the system has said something about it.
---@internal
---@param text string  The paths, a `\0` between them.
---@param say fun(text: string)
---@return string rest
function M._ask(text, say)
  for path in text:gmatch("[^%z]+") do
    vim.uv.fs_stat(path)
    say("+\0")
  end
  return ""
end

---@internal
---@param path string
function M._touch(path)
  vim.uv.fs_stat(path)
end

--- What a thread runs, in a Lua state of its own. It reads `<text>\0\0` and writes the answer of `code`
--- and one more `\0`. Nothing in an answer is empty or holds a `\0`, so two of them are the end.
---@param code string  `M._list` or `M._ask` as bytecode.
---@param ask_fd integer
---@param answer_fd integer
local function serve(code, ask_fd, answer_fd)
  local uv = vim.uv -- luacheck: ignore 431
  local work = assert(loadstring(code))
  local gone = false
  local function say(said)
    while said ~= "" and not gone do
      local written = uv.fs_write(answer_fd, said)
      if not written then
        gone = true
        return
      end
      said = said:sub(written + 1)
    end
  end
  while not gone do
    local ask = ""
    repeat
      local chunk = uv.fs_read(ask_fd, 8192)
      if not chunk or chunk == "" then return end
      ask = ask .. chunk
    until ask:sub(-2) == "\0\0"
    local ok, said = pcall(work, ask:sub(1, -3), say)
    if not ok then said = "-" .. tostring(said):gsub("%z", "") .. "\0" end
    say(said .. "\0")
  end
end

---@param worker FiletreeDirReaderWorker
---@param job FiletreeDirReaderJob
local function give(worker, job)
  worker.job = job
  worker.chunks = {}
  -- An idle thread has read everything before this, so a path always fits into the pipe.
  worker.listen()
  uv.fs_write(worker.ask_fd, job.text .. "\0\0")
end

---The answer is complete: the next question goes out before the callback runs, which may ask more.
---`done` gives the worker what waits, if anything does.
---@param worker FiletreeDirReaderWorker
---@param err? string
---@param body? string
local function finish(worker, err, body)
  local job = worker.job
  worker.job = nil
  worker.chunks = {}
  worker.done()
  if not worker.job then worker.quiet() end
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

---@param work fun(text: string, say: fun(text: string)): string  `M._list` or `M._ask`.
---@param done fun(worker: FiletreeDirReaderWorker)
---@return FiletreeDirReaderWorker|nil  nil: the system gives no thread or no pipe.
local function start(work, done)
  local asks = uv.pipe({ nonblock = false }, { nonblock = false })
  local answers = uv.pipe({ nonblock = true }, { nonblock = false })
  if not asks or not answers then return nil end
  ---@type FiletreeDirReaderWorker
  local worker = { ask_fd = asks.write, chunks = {}, listen = nil, quiet = nil, done = nil }
  worker.done = function()
    done(worker)
  end
  if not watch(worker, answers.read) then return nil end
  local ok, thread = pcall(uv.new_thread, serve, string.dump(work), asks.read, answers.write)
  if not ok or not thread then return nil end
  worker.thread = thread
  return worker
end

---@param worker FiletreeDirReaderWorker
local function next_folder(worker)
  local job = table.remove(queue, 1)
  if job then give(worker, job) end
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
    local worker = start(M._list, next_folder)
    refused = worker == nil
    if worker then
      workers[#workers + 1] = worker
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
    text = dir,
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

-- ── ask ───────────────────────────────────────────────────────────────────────

--- An answer that has not come by then is not waited for by the other questions.
local SILENT_MS = 50
--- One for each folder that is silent, and one for the rest.
local MAX_ASKING = 16
--- Less than a pipe takes at once.
local MAX_TEXT = 32000

---@type FiletreeDirReaderWorker[]
local askers = {}
---@type FiletreeDirReaderAsk[]
local asked = {}
---@type uv.uv_timer_t?
local silence = nil

---`path` and the folders above it, outermost first: which of them is silent is what is told apart.
---@param path string
---@return string[]
local function steps_of(path)
  if is_windows then path = path:gsub("\\", "/") end
  local from = path:match("^//[^/]+/[^/]+()") -- a share: the server alone is no folder
  local out = {}
  if not from then
    local drive = is_windows and path:match("^%a:/")
    if drive then out[1] = drive end
    if not drive and path:sub(1, 1) ~= "/" then return { path } end
    from = drive and 4 or 2
  end
  local slash = path:find("/", from, true)
  while slash do
    if path:sub(slash - 1, slash - 1) ~= "/" then out[#out + 1] = path:sub(1, slash - 1) end
    slash = path:find("/", slash + 1, true)
  end
  if path:sub(-1) ~= "/" then out[#out + 1] = path end
  return out
end

---@param worker FiletreeDirReaderWorker
---@return string?  The folder it waits for.
local function silent_step(worker)
  local job = worker.job --[[@as FiletreeDirReaderAsk]]
  local _, answered = table.concat(worker.chunks):gsub("%z", "")
  return job.steps[answered + 1]
end

---Hand out what waits. One question at a time as long as they are answered, so the answers come in the
---order of the questions. One that is silent is left alone with its thread, and those that would come
---past the same folder wait behind it: a drive that is gone costs one thread, not one for each file.
local function hand_out()
  while asked[1] do
    local job = asked[1]
    local idle, behind ---@type FiletreeDirReaderWorker?, FiletreeDirReaderAsk?
    for _, worker in ipairs(askers) do
      local current = worker.job --[[@as FiletreeDirReaderAsk?]]
      if not current then
        idle = worker
      else
        local left = SILENT_MS - (uv.hrtime() - current.since) / 1e6
        if left > 0 then
          silence = silence or uv.new_timer()
          if silence then silence:start(math.ceil(left), 0, hand_out) end
          return
        end
        local step = silent_step(worker)
        for _, own in ipairs(job.steps) do
          if own == step then behind = current end
        end
      end
    end
    if behind then
      table.remove(asked, 1)
      behind.behind[#behind.behind + 1] = job
    else
      if not idle and #askers < MAX_ASKING then
        idle = start(M._ask, hand_out)
        askers[#askers + 1] = idle
      end
      if not idle then
        if #askers > 0 then return end
        -- No thread to be had, no telling: go on, as it was without asking.
        table.remove(asked, 1)
        job.cb()
      else
        table.remove(asked, 1)
        job.since = uv.hrtime()
        give(idle, job)
      end
    end
  end
end

---Run `cb` on the main loop once the system has said something about every one of `paths` (that there is
---no such file is an answer, too). Looking at them there does not wait any more then. Never before this
---returns; not at all as long as one is silent, and not once Neovim ends.
---
---What `cb` is for may be over by then: that is for the caller to look at.
---@param paths string[]
---@param cb fun()
function M.ask(paths, cb)
  local steps, seen, length = {}, {}, 0
  for _, path in ipairs(paths) do
    for _, step in ipairs(path ~= "" and steps_of(path) or {}) do
      if not seen[step] then
        seen[step] = true
        steps[#steps + 1] = step
        length = length + #step + 1
      end
    end
  end
  if length > MAX_TEXT and #paths > 1 then
    local half = math.floor(#paths / 2)
    return M.ask(vim.list_slice(paths, 1, half), function()
      M.ask(vim.list_slice(paths, half + 1), cb)
    end)
  end
  local run = function()
    if vim.v.exiting == vim.NIL then cb() end
  end
  if #steps == 0 then return vim.schedule(run) end
  local text = table.concat(steps, "\0")

  -- the handlers of one event ask about the same file
  local open = vim.list_slice(asked)
  for _, worker in ipairs(askers) do
    open[#open + 1] = worker.job
    vim.list_extend(open, worker.job and worker.job.behind or {})
  end
  for _, job in ipairs(open) do
    if job.text == text then
      job.cbs[#job.cbs + 1] = run
      return
    end
  end

  ---@type FiletreeDirReaderAsk
  local job = { text = text, steps = steps, cbs = { run }, behind = {}, since = 0, cb = nil }
  job.cb = function()
    for _, each in ipairs(job.cbs) do
      vim.schedule(each)
    end
    if #job.behind > 0 then
      vim.list_extend(asked, job.behind)
      hand_out()
    elseif not asked[1] and silence then
      silence:stop()
    end
  end
  asked[#asked + 1] = job
  hand_out()
end

--- How long `ask_each` waits for all of them before it goes on with those that answer.
local ALL_MS = 200

---Run `cb(answered)` once all of `paths` have answered. If one is silent, `cb` runs with those that did,
---and again when more have. Without any path it runs at once, before this returns.
---@param paths string[]
---@param cb fun(answered: table<string, boolean>)
function M.ask_each(paths, cb)
  local answered = {} ---@type table<string, boolean>
  if #paths == 0 then return cb(answered) end
  local apart = false
  local due = false
  local function soon()
    if due then return end
    due = true
    vim.defer_fn(function()
      due = false
      if vim.v.exiting == vim.NIL then cb(answered) end
    end, 20)
  end
  local timer = vim.defer_fn(function()
    apart = true
    soon()
    for _, path in ipairs(paths) do
      M.ask({ path }, function()
        answered[path] = true
        soon()
      end)
    end
  end, ALL_MS)
  M.ask(paths, function()
    if apart then return end
    if not timer:is_closing() then
      timer:stop()
      timer:close()
    end
    for _, path in ipairs(paths) do
      answered[path] = true
    end
    cb(answered)
  end)
end

-- ── answers ───────────────────────────────────────────────────────────────────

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
