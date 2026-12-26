---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/dir_reader_spec.lua -- `util.dir_reader`, both ways an answer comes back: through a pipe the
-- loop polls (Linux, macOS) and through shared memory a timer looks at (Windows). Each lists what
-- `uv.fs_scandir` lists. The way of Windows leaves no pipe and, when nothing is asked, no active handle
-- behind; it keeps answers apart by the number of the request, takes a long one piece by piece and says
-- so when there is no memory. Folders that never answer (a stand-in in the thread, no network) get only
-- so many threads and do not stop the others.
--
--   nvim --clean --headless -u NONE -l TESTS/dir_reader_spec.lua
--
-- The way of Windows runs on every system (`_shared`); the other one is n/a on Windows.

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
local uv = vim.uv
local NAME = "filetree.util.dir_reader"
local windows = vim.fn.has("win32") == 1

---A module of its own. With `shared` it is loaded as on Windows.
---@param shared boolean
local function fresh(shared)
  local has = vim.fn.has
  vim.fn.has = function(what)
    if what == "win32" then return shared and 1 or has(what) end
    return has(what)
  end
  package.loaded[NAME] = nil
  local reader = require(NAME)
  vim.fn.has = has
  reader._shared = shared
  return reader
end

local function wait(cond)
  return vim.wait(20000, cond, 1)
end

---@return { err?: string, entries?: table }
local function read(reader, dir)
  local got
  reader.scandir(dir, function(err, entries)
    got = { err = err, entries = entries }
  end)
  wait(function()
    return got ~= nil
  end)
  return got or { err = "no answer" }
end

---What `uv.fs_scandir` says.
local function scandir(dir)
  local out = {}
  local handle = assert(uv.fs_scandir(dir))
  while true do
    local name, kind = uv.fs_scandir_next(handle)
    if not name then break end
    out[#out + 1] = { name = name, type = kind }
  end
  return out
end

-- ── the folders ───────────────────────────────────────────────────────────────

for i = 1, 3000 do -- more than a pipe holds at once
  t.put(("many/a name of some length, so that it adds up %04d"):format(i), {})
end
vim.fn.mkdir(t.path("empty"), "p")
t.put("odd/with a space", {})
t.put("odd/ümläüt ünï", {})
vim.fn.mkdir(t.path("odd/folder"), "p")
if not windows then t.put("odd/line\nbreak", {}) end
for i = 1, 12 do
  t.put(("each/%02d/only-in-%02d"):format(i, i), {})
end
vim.fn.mkdir(t.path("locked"), "p")
uv.fs_chmod(t.path("locked"), 0)

---@return integer pipes
---@return integer active
local function handles()
  local pipes, active = 0, 0
  uv.walk(function(open)
    if open:is_closing() then return end
    if open:get_type() == "pipe" then pipes = pipes + 1 end
    if open:is_active() then active = active + 1 end
  end)
  return pipes, active
end

---@param way string
---@param reader table
local function listings(way, reader)
  for _, dir in ipairs({ "many", "empty", "odd" }) do
    t.eq(
      way .. ": " .. dir .. " is listed as uv.fs_scandir lists it",
      read(reader, t.path(dir)),
      { entries = scandir(t.path(dir)) }
    )
  end
  t.eq(
    way .. ": a folder that is not there: the error of libuv",
    read(reader, t.path("nowhere")).err,
    (select(2, uv.fs_scandir(t.path("nowhere"))))
  )
  if uv.fs_scandir(t.path("locked")) then
    print("n/a  a folder that cannot be read (this system or user reads it all the same)")
  else
    t.eq(
      way .. ": a folder that cannot be read: the error of libuv",
      read(reader, t.path("locked")).err,
      (select(2, uv.fs_scandir(t.path("locked"))))
    )
  end

  -- twelve at once, so four run and the rest wait; each must get its own folder
  local got, early = {}, 0
  for i = 1, 12 do
    reader.scandir(t.path(("each/%02d"):format(i)), function(_, entries)
      got[i] = got[i] and "twice" or (entries[1] and entries[1].name)
      early = early + 1
    end)
  end
  t.eq(way .. ": a callback never runs before the call is over", early, 0)
  wait(function()
    return early == 12
  end)
  local want = {}
  for i = 1, 12 do
    want[i] = ("only-in-%02d"):format(i)
  end
  t.eq(way .. ": more requests than threads: each answered once, with its own", got, want)

  local inner
  reader.scandir(t.path("empty"), function()
    reader.scandir(t.path("each/01"), function(_, entries)
      inner = entries[1].name
    end)
  end)
  wait(function()
    return inner ~= nil
  end)
  t.eq(way .. ": asked from a callback", inner, "only-in-01")
end

-- ── the way of Windows ────────────────────────────────────────────────────────

local pipes_before, active_before = handles()
local reader = fresh(true)
listings("shared memory", reader)
local pipes, active = handles()
t.eq("shared memory: no pipe of the loop is left, and no handle is active", {
  pipes - pipes_before,
  active - active_before,
}, { 0, 0 })

-- a long answer in many pieces: nothing is cut off
reader = fresh(true)
reader._chunk = 1024
t.eq(
  "shared memory: an answer far longer than a piece comes whole",
  read(reader, t.path("many")),
  { entries = scandir(t.path("many")) }
)

-- an answer that names another request is thrown away
reader = fresh(true)
read(reader, t.path("empty"))
do
  local ffi = require("ffi")
  local shared = reader._workers[1].shared
  local stale = "+\0file/stale\0\0"
  local head = ffi.cast("volatile int32_t *", shared)
  ffi.copy(shared + 16, stale, #stale)
  head[1], head[2], head[3] = #stale, 1, 0 -- the number of no request
  head[0] = 1
  t.eq(
    "shared memory: the answer of a request that is over is thrown away",
    read(reader, t.path("each/02")),
    { entries = scandir(t.path("each/02")) }
  )
end

-- loaded anew while a thread is still busy: it writes into memory of its own, which stays
reader = fresh(true)
reader._list = function(path)
  vim.uv.sleep(400)
  return "+\0file/" .. path:match("[^/]*$") .. "\0"
end
local old
reader.scandir(t.path("late"), function(_, entries)
  old = entries[1].name
end)
local again = fresh(true)
collectgarbage()
collectgarbage()
local new = read(again, t.path("each/03"))
wait(function()
  return old ~= nil
end)
t.eq(
  "shared memory: after a reload the old request and a new one get their own answers",
  { old, new.entries },
  { "late", scandir(t.path("each/03")) }
)

-- no memory: said to the caller, and asked for again the next time
reader = fresh(true)
local alloc = reader._alloc
reader._alloc = function()
  return nil
end
local said, returned
local taken = reader.scandir(t.path("empty"), function(err, entries)
  said = { err = err, entries = entries, returned = returned }
end)
returned = true
wait(function()
  return said ~= nil
end)
t.eq("shared memory: without memory the callback gets an error, after the call", { taken, said }, {
  true,
  { err = "no memory for the answer of a folder", returned = true },
})
reader._alloc = alloc
t.eq("... and the next request is served", read(reader, t.path("empty")), { entries = {} })

-- without ffi (a Neovim built with PUC Lua): libuv's pool reads, as when there is no thread
reader = fresh(true)
do
  local ffi, preload = package.loaded.ffi, package.preload.ffi
  package.loaded.ffi = nil
  package.preload.ffi = function()
    error("no ffi")
  end
  t.eq("without ffi the folder is listed all the same", read(reader, t.path("each/04")), {
    entries = scandir(t.path("each/04")),
  })
  package.loaded.ffi, package.preload.ffi = ffi, preload
end

-- ── the way of Linux and macOS ────────────────────────────────────────────────

if windows then
  print("n/a  the polled pipe (libuv polls no pipe on Windows)")
else
  listings("polled pipe", fresh(false))
end

-- ── folders that never answer ─────────────────────────────────────────────────

--- In the thread: a folder `dead…` answers only once there is a file `release` beside it.
local function stand_in(path)
  local beside = path:match("^(.-)[/\\]dead")
  while beside and not vim.uv.fs_stat(beside .. "/release") do
    vim.uv.sleep(10)
  end
  -- The others answer first: what waits behind `dead-1` must not be looked at again with each of them.
  if path:match("dead%-1$") then vim.uv.sleep(300) end
  return "+\0file/here\0"
end

---@param way string
---@param shared boolean
---@param name string  A folder of its own for each way: its `release` file lets that way's threads go.
local function hanging(way, shared, name)
  local own = fresh(shared)
  own._list = stand_in
  own.STALL_MS = 100
  local root = t.path(name)
  vim.fn.mkdir(root, "p")
  local answers, asked = {}, 0
  local function ask(dir)
    asked = asked + 1
    own.scandir(dir, function()
      answers[dir] = (answers[dir] or 0) + 1
    end)
  end
  local function local_listed()
    local got
    own.scandir(root .. "/alive", function(_, entries)
      got = entries
    end)
    vim.wait(5000, function()
      return got ~= nil
    end, 1)
    return got and got[1].name or "no answer"
  end

  for i = 1, own.MAX_THREADS do
    ask(("%s/dead-%d"):format(root, i))
  end
  for i = 1, 20 do -- inside the ones that hang, with either separator
    ask(("%s/dead-1%ssub-%d"):format(root, i % 2 == 0 and "/" or "\\", i))
  end
  t.eq(way .. ": four folders hang: another one is listed all the same", local_listed(), "here")
  vim.wait(500, function()
    return false
  end)
  t.eq(
    way .. ": what lies inside a hanging folder gets no thread of its own",
    #own._workers,
    own.MAX_THREADS + 1
  )

  for i = 1, 40 do
    ask(("%s/dead-more-%d"):format(root, i))
  end
  local most = own.MAX_THREADS + own.MAX_SPARE
  wait(function()
    return #own._workers >= most
  end)
  vim.wait(500, function()
    return false
  end)
  t.eq(way .. ": many folders that never answer: the threads stay bounded", #own._workers, most)

  t.put(name .. "/release", {})
  local function answered()
    local n = 0
    for _, times in pairs(answers) do
      n = n + times
    end
    return n
  end
  wait(function()
    return answered() == asked
  end)
  t.eq(way .. ": once they answer, each request is answered once", answered(), asked)

  local busiest, left = 0, 30
  for i = 1, 30 do
    own.scandir(("%s/alive-%d"):format(root, i), function()
      left = left - 1
    end)
    local busy = 0
    for _, worker in ipairs(own._workers) do
      if worker.job then busy = busy + 1 end
    end
    busiest = math.max(busiest, busy)
  end
  wait(function()
    return left == 0
  end)
  t.eq(way .. ": ... and four are asked at once again", { busiest, left }, { own.MAX_THREADS, 0 })
  local _, still = handles()
  return still
end

-- ── many requests at once ────────────────────────────────────────────────────

-- Counted, not timed: a waiting request is looked at about once, not again with every answer.
do
  local own = fresh(windows)
  own._list = stand_in
  own.STALL_MS = 100
  local root = t.path("many-waiting")
  vim.fn.mkdir(root, "p")
  local left = 0
  local function ask(dir)
    left = left + 1
    own.scandir(dir, function()
      left = left - 1
    end)
  end
  local function all_but(n)
    wait(function()
      return left <= n
    end)
    return left
  end

  for i = 1, 500 do
    ask(("%s/alive-%d"):format(root, i))
  end
  t.eq("500 requests at once are all answered", all_but(0), 0)
  t.eq(
    "... each looked at once at the most",
    { own._looked <= 500, own._looked },
    { true, own._looked }
  )

  for i = 1, own.MAX_THREADS do
    ask(("%s/dead-%d"):format(root, i))
  end
  own._looked = 0
  for i = 1, 200 do
    ask(("%s/dead-1/sub-%d"):format(root, i))
  end
  for i = 1, 200 do
    ask(("%s/alive-%d"):format(root, i))
  end
  local rest = all_but(own.MAX_THREADS + 200)
  t.eq("four hang, 200 wait behind them: the 200 others are answered", rest, own.MAX_THREADS + 200)
  t.eq(
    "... and each of the 400 is looked at once",
    { own._looked <= 410, own._looked },
    { true, own._looked }
  )

  t.put("many-waiting/release", {})
  t.eq("... once those answer, all the rest are too", all_but(0), 0)
  t.eq("... without going through them again and again", { own._looked <= 1000, own._looked }, {
    true,
    own._looked,
  })
end

local _, before_hanging = handles()
t.eq(
  "shared memory: no timer stays active behind them",
  hanging("shared memory", true, "hang-shared"),
  before_hanging
)
if windows then
  print("n/a  folders that hang, polled pipe (libuv polls no pipe on Windows)")
else
  _, before_hanging = handles()
  t.eq(
    "polled pipe: no timer stays active behind them",
    hanging("polled pipe", false, "hang-pipe"),
    before_hanging
  )
end

uv.fs_chmod(t.path("locked"), 448)
t.finish("dir_reader_spec")
