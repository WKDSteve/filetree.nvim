---@module 'filetree.features.fileops.trash.device_walk'
--- Does every folder of a tree lie on one device? Asked before a delete for good where there is no list of mounts
--- (Windows, macOS), and it has to be answered before anything is touched: so `walk` is synchronous, and a large tree
--- is split over threads that are joined at once, without the event loop (20,000 folders: 2 s in one, 0.5 s in four).
---
--- `walk_async` asks the same without holding the editor: a slice of folders at a time on the main loop, the answer by
--- callback. Where the caller can wait for an answer it is the one to take.
---
--- Whatever is not clearly "nothing found" is a refusal: a folder that cannot be listed or looked at, a thread that
--- does not start, ends early or says something else than it should.

local uv = vim.uv or vim.loop

local M = {}

--- Folders looked at here before threads are worth their start.
M.LIMIT = 500
M.THREADS = 4
--- `walk_async`: a slice ends after this many folders or this many milliseconds, then the editor has its turn.
M.SLICE_FOLDERS = 500
M.SLICE_MS = 20
--- `walk_async`: the longest a whole check may take before it counts as unanswered.
M.TIMEOUT_MS = 120000
--- For specs: a chunk run in every thread before the walk, given the thread's `uv`, to stand in for the file system.
M.prelude = ""

--- Longest reason a thread reports. All reports together stay far below the buffer of a pipe: a thread must never
--- wait for the reader, which waits for the thread.
local MAX_WHY = 300

---One folder: appends its subfolders to `into`, or says why the tree must stay. Also run in the threads (dumped), so
---it uses only its arguments.
---@param fs table  `vim.uv`
---@param folder string
---@param dev integer
---@param windows boolean
---@param into (string|false)[]
---@return string? why
local function look(fs, folder, dev, windows, into)
  local scan, scan_err = fs.fs_scandir(folder)
  if not scan then return "not all of it can be read (" .. tostring(scan_err) .. ")" end
  while true do
    local name, kind = fs.fs_scandir_next(scan)
    if not name then
      -- the second value is an error then, not a kind
      if kind then return "not all of it can be read (" .. tostring(kind) .. ")" end
      return nil
    end
    local child = (folder:gsub("/$", "")) .. "/" .. name
    if windows and kind == "directory" then
      -- A mounted volume is a reparse point, which a scan calls a link: a plain folder is on the same device.
      into[#into + 1] = child
    elseif kind ~= "file" then
      -- what a scan calls a link may be a mounted volume: `fs_lstat` decides
      local found, err = fs.fs_lstat(child)
      if not found then return "not all of it can be read (" .. tostring(err) .. ")" end
      if found.type == "directory" then
        if found.dev ~= dev then return "a file system is mounted below it (" .. child .. ")" end
        into[#into + 1] = child
      end
    end
  end
end

---The body of a thread: walks `list` (folders, separated by NUL, which no name holds) and writes one line, `<n> ok` or
---`<n> <why>`. `stop` is posted once one of them has found something.
local function work(code, prelude, n, list, dev, windows, max, fd, stop)
  local fs = vim.uv
  local function run()
    if prelude ~= "" then assert(loadstring(prelude))(fs) end
    local check = assert(loadstring(code))
    local folders = {}
    for folder in list:gmatch("[^%z]+") do
      folders[#folders + 1] = folder
    end
    while #folders > 0 do
      if stop and stop:trywait() then
        stop:post() -- for the others
        return "stopped"
      end
      local why = check(fs, table.remove(folders), dev, windows, folders)
      if why then return why end
    end
    return "ok"
  end
  local ran, said = pcall(run)
  said = ran and said or ("the check failed (" .. tostring(said) .. ")")
  if said ~= "ok" and said ~= "stopped" and stop then stop:post() end
  if #said > max then
    -- not the half of a character: the last one of more than one byte goes as a whole
    said = (said:sub(1, max):gsub("[\194-\244][\128-\191]*$", ""))
  end
  fs.fs_write(fd, n .. " " .. (said:gsub("%c", "?")) .. "\n")
end

---@param folders string[]  Not empty.
---@param dev integer
---@param windows boolean
---@return string? why
local function in_threads(folders, dev, windows)
  local pipe = uv.pipe()
  if not pipe then return "it cannot be checked (no pipe)" end
  local made, stop = pcall(uv.new_sem, 0)
  local code = string.dump(look)
  local count = math.min(M.THREADS, #folders)
  local threads, failed = {}, nil
  for n = 1, count do
    local part = {}
    for i = n, #folders, count do
      part[#part + 1] = folders[i]
    end
    local ran, thread, err = pcall(
      uv.new_thread,
      work,
      code,
      M.prelude,
      n,
      table.concat(part, "\0"),
      dev,
      windows,
      MAX_WHY,
      pipe.write,
      made and stop or nil
    )
    if not ran or not thread then
      failed = "it cannot be checked (" .. tostring(ran and err or thread) .. ")"
      break
    end
    threads[#threads + 1] = thread
  end
  for _, thread in ipairs(threads) do
    thread:join()
  end
  uv.fs_close(pipe.write)
  local chunks = {}
  while true do
    local chunk = uv.fs_read(pipe.read, 4096)
    if not chunk or chunk == "" then break end
    chunks[#chunks + 1] = chunk
  end
  uv.fs_close(pipe.read)
  if failed then return failed end

  local said = {}
  for line in table.concat(chunks):gmatch("[^\n]+") do
    local n, what = line:match("^(%d+) (.*)$")
    if n then said[tonumber(n)] = what end
  end
  local unclear
  for n = 1, count do
    local what = said[n]
    if what == nil then
      unclear = "it cannot be checked (a part of the check did not answer)"
    elseif what ~= "ok" and what ~= "stopped" then
      return what
    end
  end
  if unclear then return unclear end
  -- "stopped" without anybody who found something is no answer either
  for n = 1, count do
    if said[n] ~= "ok" then return "it cannot be checked (the check was cut short)" end
  end
end

---Why the tree below the folder `root` (itself on `dev`) must stay; nil when all of it lies on `dev`. Links are not
---followed.
---@param root string  Absolute.
---@param dev integer
---@param windows boolean
---@return string? why
function M.walk(root, dev, windows)
  local folders, at = { root }, 1
  while at <= #folders do
    if at > M.LIMIT then
      local rest = {}
      for i = at, #folders do
        rest[#rest + 1] = folders[i]
      end
      return in_threads(rest, dev, windows)
    end
    local why = look(uv, folders[at], dev, windows, folders)
    if why then return why end
    at = at + 1
  end
end

---`M.walk` in slices on the main loop. A tree of one slice is answered before this returns, a larger one later.
---`done` is called exactly once: with nil only when every folder was looked at and lies on `dev`; a failure, the
---time limit and `cancel` give a reason.
---@param root string  Absolute.
---@param dev integer
---@param windows boolean
---@param done fun(why: string?)
---@return fun(why: string) cancel  Ends a check that is still running; nothing happens after the answer.
function M.walk_async(root, dev, windows, done)
  ---@type (string|false)[]
  local folders = { root }
  local at = 1
  local started = uv.hrtime()
  local answered = false
  local function answer(why)
    if answered then return end
    answered = true
    done(why)
  end

  local step
  local function slice()
    local from, count = uv.hrtime(), 0
    while at <= #folders do
      if count >= M.SLICE_FOLDERS or (uv.hrtime() - from) / 1e6 >= M.SLICE_MS then return false end
      local why = look(uv, folders[at] --[[@as string]], dev, windows, folders)
      if why then return true, why end
      folders[at] = false -- not needed any more
      at, count = at + 1, count + 1
    end
    return true
  end
  step = function()
    if answered then return end
    if (uv.hrtime() - started) / 1e6 >= M.TIMEOUT_MS then
      return answer("it cannot be checked (the check took too long)")
    end
    local ran, over, why = pcall(slice)
    if not ran then return answer("it cannot be checked (" .. tostring(over) .. ")") end
    if over then return answer(why) end
    -- a timer, not `vim.schedule` alone: keys that wait are read in between
    local waits = pcall(vim.defer_fn, step, 1)
    if not waits then answer("it cannot be checked (no timer)") end
  end
  step()
  return answer
end

return M
