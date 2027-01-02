---@module 'filetree.util.dir_reader'
---@brief Ask a folder something without tying Neovim's end to its answer.
---@description
--- A libuv request with a callback (`uv.fs_scandir(dir, cb)`) runs in libuv's thread pool, and one that
--- has started cannot be cancelled. When Neovim ends it runs its event loop until every request has
--- come back, after `VimLeave`, so nothing can step in there. A folder that never answers (a network
--- drive that is gone) then keeps the process alive for good.
---
--- The requests here run in threads of their own (`uv.new_thread`), which end with the process. The
--- questions go to a thread through a pipe that only the thread reads. How its answer comes back
--- depends on the system:
---
--- - Linux, macOS: through a second pipe, which the loop polls and stops polling without waiting. The
---   pipe stays open until the process ends. A thread that answers while Neovim ends would otherwise
---   write into a closed one, and SIGPIPE, which Neovim does not ignore any more by then, would be its
---   exit code.
--- - Windows: through memory the two share, which the loop looks at with a timer while an answer is
---   due. libuv cannot poll a pipe there, and reading one leaves a read pending that may be reported to
---   the loop from outside (`PostQueuedCompletionStatus`), which ends the process hard when the loop is
---   closed by then. Here no thread reports anything to the loop, and no read of the loop is pending.
---   The memory comes from `malloc` and is never freed: a thread may write into it for as long as the
---   process lives. A long answer comes piece by piece. Without `ffi` there is no shared memory: libuv's
---   pool reads then, as when there is no thread.
---
--- - `scandir(dir, cb)`: the entries of a folder, as `uv.fs_scandir` lists them
--- - `touch(path, cb)`: only whether the system says anything about a path, nothing is listed
--- - `answers(paths, ms)`: which of these paths the system says anything about in time
---
--- A thread is started for the first request and kept for the next one. As many as libuv's pool has
--- run at once, the rest wait their turn. A thread that has had nothing back for `STALL_MS` hangs: it
--- no longer counts among them, and up to `MAX_SPARE` more threads are started for the requests that
--- wait. A request for the folder it hangs on, or for one inside it, does not get one of those. With all
--- `MAX_THREADS + MAX_SPARE` threads hanging, the rest wait until one comes back.

local uv = vim.uv

local M = {}

--- Threads that list folders at the same time (the size of libuv's own pool), not counting those that
--- hang.
M.MAX_THREADS = 4
--- Threads there may be on top of those, so that folders that never answer do not stop the others.
M.MAX_SPARE = 8
--- How long a thread may have nothing back before it counts as hanging.
M.STALL_MS = 1000

---@class FiletreeDirReaderEntry
---@field name string
---@field type string  As `uv.fs_scandir_next` gives it ("file", "directory", "link", "unknown" ...).

---@class FiletreeDirReaderJob
---@field dir string
---@field touch? boolean   Only ask about the folder, list nothing.
---@field number? integer  Which request this is; an answer that names another one is thrown away.
---@field key? string      `dir` as `within` compares it, made once.
---@field stuck? boolean   It has been seen hanging: requests may be set aside because of it.
---@field cb fun(err?: string, body?: string)

---@class FiletreeDirReaderWorker
---@field thread? uv.luv_thread_t
---@field listen fun()        Wait for an answer. Only while one is due: an idle thread keeps no handle active.
---@field shared? ffi.cdata*  Windows: the memory the answer comes through (`HEAD` bytes, then a piece).
---@field waiting? boolean    Windows: an answer is due, the timer looks for it.
---@field failed? string      Windows: a piece of the answer in hand could not be kept.
---@field quiet fun()
---@field ask_fd integer      The questions.
---@field job? FiletreeDirReaderJob  The one in hand; nil: idle.
---@field since? integer      `uv.hrtime()` of the question, or of the last piece of its answer.
---@field chunks string[]     What has come of its answer.

---@type FiletreeDirReaderWorker[]
local workers = {}
--- For specs: the threads of this module.
---@internal
M._workers = workers
---@class FiletreeDirReaderLine  Requests in the order they came, taken from the front.
---@field first integer
---@field last integer
---@field [integer] FiletreeDirReaderJob

---@type FiletreeDirReaderLine  Those that wait for a thread.
local queue = { first = 1, last = 0 }
--- Those found behind a folder that hangs: not looked at again until one that hangs answers, or fewer
--- than `MAX_THREADS` threads are busy.
---@type FiletreeDirReaderLine
local held = { first = 1, last = 0 }
--- For specs: how often a waiting request has been looked at.
---@internal
M._looked = 0

---@param line FiletreeDirReaderLine
---@param job FiletreeDirReaderJob
local function push(line, job)
  line.last = line.last + 1
  line[line.last] = job
end

---@param line FiletreeDirReaderLine  Not an empty one.
---@return FiletreeDirReaderJob
local function pop(line)
  local job = line[line.first]
  line[line.first] = nil
  line.first = line.first + 1
  return job
end

---@param job FiletreeDirReaderJob
---@return string key  The folder with `/` between its parts and one at the end.
local function key(job)
  if not job.key then job.key = job.dir:gsub("\\", "/"):gsub("/+$", "") .. "/" end
  return job.key
end

--- What was set aside behind `done`, a request that hung and is over now, goes back to the front of the
--- queue, in its order: it is older. The rest waits behind folders that still hang and is not looked at
--- again.
---@param done FiletreeDirReaderJob
local function release(done)
  local root = key(done)
  local kept = {} ---@type FiletreeDirReaderJob[]  Newest first.
  for i = held.last, held.first, -1 do
    local job = held[i]
    held[i] = nil
    if key(job):sub(1, #root) == root then
      queue.first = queue.first - 1
      queue[queue.first] = job
    else
      kept[#kept + 1] = job
    end
  end
  held.first, held.last = 1, 0
  for i = #kept, 1, -1 do
    push(held, kept[i])
  end
end
--- The system gave no thread or no pipe: it is not asked again.
local refused = false
--- Requests made so far; each takes the next number.
local asked = 0

--- The way of Windows (shared memory and a timer). Specs set it to run that way on every system.
---@internal
M._shared = vim.fn.has("win32") == 1
--- Bytes of one piece of an answer in the shared memory. A whole large folder has to fit into one: each
--- further piece is a wait of the thread and one of the loop, some 45 ms on Windows. 4 MiB holds the listing
--- of some 150,000 entries; a thread keeps its memory for good, and there are at most `MAX_THREADS` of them.
---@internal
M._chunk = 4 * 1024 * 1024

--- Bytes in front of the piece, four int32: "a piece is there", its length, "it is the last one", the
--- number of the request.
local HEAD = 16
--- How the timer looks for an answer. For `EAGER_NS` after a question it looks with every turn of the
--- loop: most folders answer within that, and a timer of 1 ms is as long as some 15 ms on Windows.
--- After that it waits, 1 ms first and then twice as long each time, up to `POLL_MAX` ms.
local EAGER_NS, POLL_MAX = 2e6, 20

--- Memory for one thread. Never freed.
---@internal
---@param bytes integer
---@return ffi.cdata*? memory  nil: there is none.
function M._alloc(bytes)
  local ffi = require("ffi")
  pcall(ffi.cdef, "void *malloc(size_t size);")
  local ok, memory = pcall(function()
    return ffi.cast("uint8_t *", ffi.C.malloc(bytes))
  end)
  if not ok or memory == nil then return nil end
  return memory
end

--- A full memory barrier where the processor needs one between "the data" and "it is there". x86 and
--- x64 keep the order of stores (and of loads) as written, so there it is nothing. Handed to the thread
--- as bytecode, too.
---@internal
function M._barrier()
  local ffi = require("ffi")
  if ffi.arch == "x86" or ffi.arch == "x64" then return end
  local name = ffi.os == "Windows" and "FlushProcessWriteBuffers"
    or ffi.os == "OSX" and "OSMemoryBarrier"
  if not name then return end
  pcall(ffi.cdef, "void " .. name .. "(void);")
  pcall(function()
    ffi.C[name]()
  end)
end

--- What a thread asks the system. Handed to it as bytecode, so nothing from outside is visible in here.
--- The answer is `+\0` and `<type>/<name>\0` for each entry, or `-<error>\0`.
---@internal
---@param path string
---@return string
function M._list(path)
  -- "\1" in front: only whether the path answers (no path holds that byte)
  if path:byte(1) == 1 then
    vim.uv.fs_stat(path:sub(2))
    return "+\0"
  end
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

--- The functions above as they were written. A thread gets one as bytecode, which carries no upvalues: a
--- function somebody has wrapped since (telemetry counting the calls of every module does) would arrive there
--- as a wrapper with nothing to call, and the thread would die without an answer.
local unwrapped = { _list = M._list, _touch = M._touch, _barrier = M._barrier }

---The bytecode of `M[name]`, or of the function as written when the one there now cannot be handed over. A
---stand-in without upvalues (a spec) is handed over as it is.
---@param name "_list"|"_touch"|"_barrier"
---@return string
local function code_of(name)
  local fn = M[name]
  if debug.getinfo(fn, "u").nups > 0 then fn = unwrapped[name] end
  return string.dump(fn)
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

--- What a thread runs on the way of Windows. As `serve`, but the question is `<number> <path>\0` and
--- the answer goes into the memory at address `at`: piece by piece, the next one only after the loop
--- has taken the one before. "A piece is there" is written last and read first.
---@param code string  `M._list` as bytecode.
---@param fence string  `M._barrier` as bytecode.
---@param ask_fd integer
---@param at number
---@param head_bytes integer
---@param size integer  Bytes of one piece.
local function serve_shared(code, fence, ask_fd, at, head_bytes, size)
  local uv = vim.uv -- luacheck: ignore 431
  local ffi = require("ffi")
  local list = assert(loadstring(code))
  local barrier = assert(loadstring(fence))
  local head = ffi.cast("volatile int32_t *", at)
  local data = ffi.cast("uint8_t *", at) + head_bytes
  while true do
    local ask = ""
    repeat
      local chunk = uv.fs_read(ask_fd, 8192)
      if not chunk or chunk == "" then return end
      ask = ask .. chunk
    until ask:sub(-1) == "\0"
    local number, path = ask:match("^(%d+) (.*)%z$")
    local ok, said = pcall(function()
      return list(path) .. "\0"
    end)
    if not ok then said = "-" .. tostring(said):gsub("%z", "") .. "\0\0" end
    local bytes = ffi.cast("const uint8_t *", said)
    local from = 0
    repeat
      -- the loop may have ended for good: then this sleeps until the process does
      while head[0] ~= 0 do
        uv.sleep(1)
      end
      local length = math.min(size, #said - from)
      ffi.copy(data, bytes + from, length)
      from = from + length
      head[1] = length
      head[2] = from >= #said and 1 or 0
      head[3] = tonumber(number)
      barrier()
      head[0] = 1 -- last: whoever sees it sees the rest, too
    until from >= #said
  end
end

---@param worker FiletreeDirReaderWorker
---@param job FiletreeDirReaderJob
local function give(worker, job)
  asked = asked % 2000000000 + 1
  job.number = asked
  worker.job = job
  worker.since = uv.hrtime()
  worker.chunks = {}
  worker.failed = nil
  -- An idle thread has read everything before this, so a path always fits into the pipe.
  worker.listen()
  local question = (job.touch and "\1" or "") .. job.dir .. "\0"
  if worker.shared then question = job.number .. " " .. question end
  uv.fs_write(worker.ask_fd, question)
end

--- Gives out the requests that wait, as far as there are threads for them. Defined below.
---@type fun()
local pump

---The answer is complete: the next question goes out before the callback runs, which may ask more.
---@param worker FiletreeDirReaderWorker
---@param err? string
---@param body? string
local function finish(worker, err, body)
  local job = worker.job
  worker.job = nil
  worker.chunks = {}
  if job and job.stuck then release(job) end
  pump()
  if not worker.job then worker.quiet() end
  if job then job.cb(err, body) end
end

---The whole answer, as the thread said it (the entries or the error, and one more `\0`).
---@param worker FiletreeDirReaderWorker
---@param said string
local function deliver(worker, said)
  if said:sub(1, 1) == "+" then
    finish(worker, nil, said:sub(3, -2))
  else
    finish(worker, said:sub(2, -3), nil)
  end
end

---@param worker FiletreeDirReaderWorker
---@param data string
local function receive(worker, data)
  worker.since = uv.hrtime()
  local chunks = worker.chunks
  chunks[#chunks + 1] = data
  -- the two bytes of the end may come in two pieces
  local tail = #data > 1 and data:sub(-2) or (chunks[#chunks - 1] or ""):sub(-1) .. data
  if tail ~= "\0\0" then return end
  deliver(worker, table.concat(chunks))
end

---Have the loop watch `fd` for `worker`, without handing it over: Neovim closes what the loop owns.
---@param worker FiletreeDirReaderWorker
---@param fd integer
---@return boolean watched
local function watch(worker, fd)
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

-- ── the way of Windows: shared memory and a timer ────────────────────────────

---@type uv.uv_timer_t?
local timer
local delay, eager_until = 0, 0
local tick

---Look soon.
local function arm()
  ---@cast timer -? `start_shared` has made it, or nobody waits
  delay, eager_until = 0, uv.hrtime() + EAGER_NS
  timer:start(delay, 0, tick)
end

---Take the piece the thread has put there, if it has.
---@param worker FiletreeDirReaderWorker
local function take(worker)
  local ffi = require("ffi")
  local head = ffi.cast("volatile int32_t *", worker.shared)
  if head[0] ~= 1 then return end -- first: nothing else is read before the piece is there
  M._barrier()
  local job = worker.job
  if not job or head[3] ~= job.number then
    head[0] = 0 -- of a request that is over: thrown away
    return arm()
  end
  worker.since = uv.hrtime()
  local last = head[2] == 1
  local kept_it, why = pcall(function()
    worker.chunks[#worker.chunks + 1] = ffi.string(worker.shared + HEAD, head[1])
  end)
  if not kept_it then worker.failed = tostring(why) end
  head[0] = 0 -- the thread may write again from here on
  if not last then return arm() end -- the next piece is on its way
  worker.waiting = false
  local whole, said = pcall(table.concat, worker.chunks)
  if worker.failed or not whole then return finish(worker, worker.failed or tostring(said), nil) end
  deliver(worker, said)
end

tick = function()
  ---@cast timer -? it is what calls this
  if uv.hrtime() >= eager_until then delay = math.min(math.max(delay * 2, 1), POLL_MAX) end
  -- armed before any callback: one that raises does not end the looking
  timer:start(delay, 0, tick)
  for _, worker in ipairs(workers) do
    if worker.waiting then take(worker) end
  end
  for _, worker in ipairs(workers) do
    if worker.waiting then return end
  end
  timer:stop()
end

---@return FiletreeDirReaderWorker|nil worker  nil: no `ffi`, no memory, no thread or no pipe.
---@return string|nil no_memory  Set when it is the memory that is missing.
local function start_shared()
  local has_ffi, ffi = pcall(require, "ffi")
  if not has_ffi then return nil end
  local asks = uv.pipe({ nonblock = false }, { nonblock = false })
  timer = timer or uv.new_timer()
  if not asks or not timer then return nil end
  -- Not from `ffi.new`: that memory belongs to this Lua state and goes with it, while the thread may
  -- still write, also after a reload of this module and while Neovim ends.
  local shared = M._alloc(HEAD + M._chunk)
  if not shared then return nil, "no memory for the answer of a folder" end
  ffi.fill(shared, HEAD)
  local worker ---@type FiletreeDirReaderWorker
  worker = {
    ask_fd = asks.write,
    chunks = {},
    shared = shared,
    listen = function()
      worker.waiting = true
      arm()
    end,
    quiet = function()
      worker.waiting = false
    end,
  }
  local started, thread = pcall(
    uv.new_thread,
    serve_shared,
    code_of("_list"),
    code_of("_barrier"),
    asks.read,
    -- a number holds it: no system gives a process addresses beyond 2^53
    tonumber(ffi.cast("uintptr_t", shared)),
    HEAD,
    M._chunk
  )
  if not started or not thread then return nil end
  worker.thread = thread
  return worker
end

---@return FiletreeDirReaderWorker|nil  nil: the system gives no thread or no pipe.
local function start_piped()
  local asks = uv.pipe({ nonblock = false }, { nonblock = false })
  local answers = uv.pipe({ nonblock = true }, { nonblock = false })
  if not asks or not answers then return nil end
  -- `listen` and `quiet` come from `watch`
  ---@type FiletreeDirReaderWorker
  local worker = { ask_fd = asks.write, chunks = {} } --[[@as any]]
  if not watch(worker, answers.read) then return nil end
  local ok, thread = pcall(uv.new_thread, serve, code_of("_list"), asks.read, answers.write)
  if not ok or not thread then return nil end
  worker.thread = thread
  return worker
end

---@return FiletreeDirReaderWorker|nil worker
---@return string|nil no_memory
local function start()
  local worker, no_memory
  if M._shared then
    worker, no_memory = start_shared()
  else
    worker = start_piped()
  end
  workers[#workers + 1] = worker
  return worker, no_memory
end

---`fn` from the loop, after the caller is done.
---@param fn fun()
local function later(fn)
  local once = assert(uv.new_timer())
  once:start(0, 0, function()
    once:close()
    fn()
  end)
end

---@param worker FiletreeDirReaderWorker  A busy one.
---@param now integer
---@return boolean
local function hangs(worker, now)
  return now - worker.since >= M.STALL_MS * 1e6
end

---@class FiletreeDirReaderState  The threads as they are now, kept up to date while requests are handed out.
---@field busy integer
---@field hanging integer                  Of the busy ones.
---@field idle FiletreeDirReaderWorker[]
---@field stuck string[]                   The folders of the hanging ones, as `key` makes them.

---@return FiletreeDirReaderState
local function survey()
  local now = uv.hrtime()
  local state = { busy = 0, hanging = 0, idle = {}, stuck = {} }
  for _, worker in ipairs(workers) do
    if not worker.job then
      state.idle[#state.idle + 1] = worker
    else
      state.busy = state.busy + 1
      if hangs(worker, now) then
        worker.job.stuck = true
        state.hanging = state.hanging + 1
        state.stuck[state.hanging] = key(worker.job)
      end
    end
  end
  return state
end

--- Whether any request could be handed out. From `MAX_THREADS` busy ones on only threads that hang make
--- room.
---@param state FiletreeDirReaderState
---@return boolean
local function room(state)
  if state.busy >= M.MAX_THREADS and state.busy - state.hanging >= M.MAX_THREADS then
    return false
  end
  return state.idle[1] ~= nil or (#workers < M.MAX_THREADS + M.MAX_SPARE and not refused)
end

--- Whether `job` gets none of the room that threads that hang have made: what is behind one of them
--- would most likely hang as well, and take it from folders that answer.
---@param state FiletreeDirReaderState
---@param job FiletreeDirReaderJob
---@return boolean
local function behind(state, job)
  if state.busy < M.MAX_THREADS then return false end
  for _, root in ipairs(state.stuck) do
    if key(job):sub(1, #root) == root then return true end
  end
  return false
end

--- Hand `job` to an idle thread, or to one more.
---@param state FiletreeDirReaderState  One with `room`.
---@param job FiletreeDirReaderJob
---@return boolean given
---@return string|nil no_memory
local function hand(state, job)
  local worker = table.remove(state.idle, 1)
  local no_memory
  if not worker then
    worker, no_memory = start()
    if not worker then
      refused = not no_memory
      return false, no_memory
    end
  end
  give(worker, job)
  state.busy = state.busy + 1
  return true
end

---@type uv.uv_timer_t?
local stall_timer

---While requests wait: look again when the next busy thread starts to count as hanging. Without one
---only an answer changes anything, and that looks by itself.
local function watch_stalls()
  local now = uv.hrtime()
  local soonest ---@type number?
  if queue.first <= queue.last then
    for _, worker in ipairs(workers) do
      if worker.job and not hangs(worker, now) then
        local left = worker.since + M.STALL_MS * 1e6 - now
        soonest = math.min(soonest or left, left)
      end
    end
  end
  if not soonest then
    if stall_timer then stall_timer:stop() end
    return
  end
  stall_timer = stall_timer or uv.new_timer()
  if stall_timer then stall_timer:start(math.ceil(soonest / 1e6), 0, pump) end
end

pump = function()
  if queue.first <= queue.last or held.first <= held.last then
    local state = survey()
    while room(state) do
      -- with a thread free in any case, what was set aside goes first
      local line = (state.busy < M.MAX_THREADS and held.first <= held.last) and held or queue
      local job = line[line.first]
      if not job then break end
      M._looked = M._looked + 1
      if behind(state, job) then
        push(held, pop(line))
      elseif hand(state, job) then
        pop(line)
      else
        break
      end
    end
  end
  watch_stalls()
end

---@param job FiletreeDirReaderJob
---@return boolean taken
local function submit(job)
  local state = survey()
  local given, no_memory = false, nil
  if room(state) and not behind(state, job) then
    given, no_memory = hand(state, job)
  end
  if given then return true end
  if #workers == 0 then
    if not no_memory then return false end
    later(function()
      job.cb(no_memory, nil)
    end)
    return true
  end
  push(queue, job)
  watch_stalls()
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

---`cb` runs once the system has said something about `path` (that there is nothing is an answer, too). Never
---blocks, never before this returns, and never at all for a path that never answers. As `scandir`, but nothing
---is listed.
---@param path string
---@param cb fun()
function M.touch(path, cb)
  local taken = submit({
    dir = path,
    touch = true,
    cb = function()
      cb()
    end,
  })
  -- no thread to be had: ask all the same, in libuv's pool
  if not taken then uv.fs_stat(path, function()
    cb()
  end) end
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
        pcall(loadstring(code) --[[@as function]], name)
        shared[number] = 1
        number = number + 1
      end
    end, code_of("_touch"), table.concat(names, "\0", first, last), first, address)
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
