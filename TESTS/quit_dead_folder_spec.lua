---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/quit_dead_folder_spec.lua -- Neovim ends although a folder does not answer (a network drive that
-- is gone), and what has to be saved is saved.
--
-- No network and no mount: from the moment a child Neovim calls `die()`, whatever looks below the folder
-- `dead` sleeps for good. In the main thread that is a stand-in for the functions that look, for a request
-- with a callback a sleeping job in libuv's pool, for `util.dir_reader` a sleeping thread.
--
--   nvim --clean --headless -u NONE -l TESTS/quit_dead_folder_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
local uv = vim.uv

--- A child that has not ended by then hangs. Far above what a busy machine needs.
local HANGS_MS = 15000

-- ── the reader ────────────────────────────────────────────────────────────────

local reader = require("filetree.util.dir_reader")

---@param dir string
---@return { err?: string, entries?: table }
local function read(dir)
  local got
  reader.scandir(dir, function(err, entries)
    got = { err = err, entries = entries }
  end)
  vim.wait(10000, function()
    return got ~= nil
  end, 1)
  return got or { err = "no answer" }
end

for i = 1, 3000 do -- more than a pipe holds at once
  t.put(("many/a name of some length, so that it adds up %04d"):format(i), {})
end
t.put("many/ünï.txt", {})
vim.fn.mkdir(t.path("many/folder"), "p")
vim.fn.mkdir(t.path("empty"), "p")
local want = {}
local handle = assert(uv.fs_scandir(t.path("many")))
while true do
  local name, kind = uv.fs_scandir_next(handle)
  if not name then break end
  want[#want + 1] = { name = name, type = kind }
end
t.eq("a folder is listed as uv.fs_scandir lists it", read(t.path("many")).entries, want)
t.eq("an empty one has no entries", read(t.path("empty")), { entries = {} })
t.eq(
  "one that is not there: the error of libuv",
  read(t.path("nowhere")).err,
  (select(2, uv.fs_scandir(t.path("nowhere"))))
)
local came = 0
for _ = 1, 50 do
  reader.scandir(t.path("empty"), function()
    came = came + 1
  end)
end
t.eq("a callback never runs before the call is over", came, 0)
vim.wait(10000, function()
  return came == 50
end, 1)
t.eq("more requests than threads: each is answered once", came, 50)
local active = 0
uv.walk(function(open)
  if open:get_type() == "pipe" and open:is_active() then active = active + 1 end
end)
t.eq("a thread with nothing to do keeps no handle active", active, 0)
t.eq(
  "a path that is not there answers, too",
  reader.answers({ t.path("empty"), t.path("nowhere"), t.path("empty") }, 10000),
  { [t.path("empty")] = true, [t.path("nowhere")] = true }
)
t.eq("nothing asked, nothing waited for", reader.answers({}, 10000), {})
local touch = reader._touch
reader._touch = function(path)
  while path:find("silent", 1, true) do
    vim.uv.sleep(1000)
  end
end
local before = uv.hrtime()
t.eq(
  "a silent one does not hold up those behind it",
  reader.answers({ t.path("silent"), t.path("empty"), "" }, 2000),
  { [t.path("silent")] = false, [t.path("empty")] = true, [""] = true }
)
t.eq("... and is waited for no longer than asked", (uv.hrtime() - before) / 1e6 < 10000, true)

-- Reading an empty pipe waits for a writer on Windows, whatever `nonblock` says, and a loop that runs
-- lets timers put work on the main loop: neither may happen here, on any system.
local used = {}
local real = { fs_read = uv.fs_read, pipe = uv.pipe, run = uv.run, wait = vim.wait }
for name, fn in pairs(real) do
  (name == "wait" and vim or uv)[name] = function(...)
    used[#used + 1] = name
    return fn(...)
  end
end
reader.answers({ t.path("silent"), t.path("empty") }, 200)
for name, fn in pairs(real) do
  (name == "wait" and vim or uv)[name] = fn
end
t.eq("no pipe is read and the event loop stands still", used, {})

-- a thread that answers after the call is over: `late` does so in the middle of the next call
reader._touch = function(path)
  if path:find("late", 1, true) then vim.uv.sleep(4000) end
  while path:find("silent", 1, true) do
    vim.uv.sleep(1000)
  end
end
before = uv.hrtime()
t.eq("one that answers too late counts as silent", reader.answers({ t.path("late") }, 300), {
  [t.path("late")] = false,
})
t.eq("... without waiting for it", (uv.hrtime() - before) / 1e6 < 3000, true)
collectgarbage()
collectgarbage()
t.eq(
  "... and its answer does not get into the next call",
  reader.answers({ t.path("silent"), t.path("empty") }, 5000),
  { [t.path("silent")] = false, [t.path("empty")] = true }
)
reader._touch = touch
t.eq("... nor into the one after it", reader.answers({ t.path("empty") }, 10000), {
  [t.path("empty")] = true,
})

-- no ffi (a Neovim built with PUC Lua): never a wait, and the session is saved as if all was well
local ffi = package.loaded.ffi
local ffi_preload = package.preload.ffi
package.loaded.ffi = nil
package.preload.ffi = function()
  error("no ffi")
end
before = uv.hrtime()
t.eq("without ffi everything counts as answered", reader.answers({ t.path("silent") }, 10000), {
  [t.path("silent")] = true,
})
t.eq("... at once", (uv.hrtime() - before) / 1e6 < 3000, true)
package.loaded.ffi, package.preload.ffi = ffi, ffi_preload

-- the way of Windows, on every system: there the loop reads the pipe of `scandir` itself
do
  local has = vim.fn.has
  vim.fn.has = function(what)
    return what == "win32" and 1 or has(what)
  end
  package.loaded["filetree.util.dir_reader"] = nil
  local ours = reader
  local polls, new_poll = 0, uv.new_poll
  uv.new_poll = function(...)
    polls = polls + 1
    return new_poll(...)
  end
  reader = require("filetree.util.dir_reader")
  t.eq("as on Windows: a folder is listed", read(t.path("many")).entries, want)
  t.eq("... one that is not there: an error", read(t.path("nowhere")).err ~= nil, true)
  t.eq(
    "... which paths answer",
    reader.answers({ t.path("empty"), t.path("nowhere") }, 10000),
    { [t.path("empty")] = true, [t.path("nowhere")] = true }
  )
  t.eq("... and nothing is polled", polls, 0)
  vim.fn.has, uv.new_poll = has, new_poll
  reader = ours
  package.loaded["filetree.util.dir_reader"] = ours
end

-- ── leaving ───────────────────────────────────────────────────────────────────

--- What every child starts with.
local PRELUDE = [[
local work, dead = %q, %q
vim.opt.rtp = %q
vim.o.swapfile = false
vim.fn.stdpath = function() return work .. "/data" end
local uv = vim.uv
vim.notify = function(msg) vim.fn.writefile({ msg }, work .. "/said", "a") end

function die()
  vim.env.FT_DEAD = dead
  local function stuck(path)
    path = type(path) == "string" and path:gsub("\\", "/") or ""
    return path == dead or path:sub(1, #dead + 1) == dead .. "/"
  end
  for _, name in ipairs({ "fs_stat", "fs_lstat", "fs_realpath", "fs_scandir", "fs_access", "fs_open" }) do
    local real = uv[name]
    uv[name] = function(path, ...)
      if not stuck(path) then return real(path, ...) end
      if name == "fs_scandir" and ... then
        -- with a callback: one of the threads of libuv's pool does not come back
        return uv.new_work(function() while true do vim.uv.sleep(1000) end end, function() end):queue()
      end
      while true do uv.sleep(1000) end
    end
  end
  for _, name in ipairs({ "isdirectory", "filereadable", "readdir", "readfile", "glob", "resolve" }) do
    local real = vim.fn[name]
    vim.fn[name] = function(path, ...)
      while stuck(path) do uv.sleep(1000) end
      return real(path, ...)
    end
  end
  -- the threads of the reader: only their Lua state sees these
  local ok, reader = pcall(require, "filetree.util.dir_reader")
  if not ok then return end
  local function sleeper(path)
    local gone = vim.uv.os_getenv("FT_DEAD")
    path = path:gsub("\\", "/")
    while path == gone or path:sub(1, #gone + 1) == gone .. "/" do vim.uv.sleep(1000) end
    return "+\0"
  end
  reader._list, reader._touch = sleeper, sleeper
end

local function tree(root)
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_cursor(win, { 1, 0 })
  return {
    name = "stub",
    get_winid = function() return win end,
    get_root_path = function() return root end,
    get_expanded_paths = function() return { root .. "/open" } end,
  }
end

---What the store holds of the time before.
local function stored(key)
  vim.fn.mkdir(work .. "/data/filetree", "p")
  vim.fn.writefile({ vim.json.encode({ [key] = { adapter = "stub", cursor = 7, topline = 1, expanded = {} } }) },
    work .. "/data/filetree/sessions.json")
end

local function session(adapter)
  require("filetree.features.infra.project_root").setup({ enabled = true, markers = { ".git" } }, {})
  local s = require("filetree.features.org.session")
  s.setup({ enabled = true, auto_save = true, auto_restore = false }, adapter)
  return s
end

local function quit()
  vim.fn.writefile({ tostring(uv.hrtime()) }, work .. "/left")
  vim.cmd("qall")
end
]]

---Run `body` in a Neovim of its own. It ends with `quit()`.
---@param name string
---@param body string
---@return { ended: boolean, ms?: number, said: string, store: table }
local function leave(name, body)
  local work = t.path(name)
  vim.fn.mkdir(work .. "/dead/.git", "p")
  vim.fn.mkdir(work .. "/alive/.git", "p")
  t.put(name .. "/dead/a.txt", { "a" })
  t.put(name .. "/alive/b.txt", { "b" })
  t.put(name .. ".lua", vim.split(PRELUDE:format(work, work .. "/dead", vim.o.rtp) .. body, "\n"))
  local child = vim
    .system({
      vim.v.progpath,
      "-n",
      "-i",
      "NONE",
      "--clean",
      "--headless",
      "-u",
      "NONE",
      "-S",
      t.path(name .. ".lua"),
    }, { text = true, timeout = HANGS_MS })
    :wait()
  local over = uv.hrtime()
  local left = tonumber((t.cat(name .. "/left")))
  local ok, store = pcall(vim.json.decode, t.cat(name .. "/data/filetree/sessions.json") or "{}")
  if not left then print("  the child did not get to :qall: " .. tostring(child.stderr)) end
  return {
    ended = left ~= nil and child.code == 0 and child.signal == 0,
    ms = left and (over - left) / 1e6,
    said = ((t.cat(name .. "/said") or ""):gsub("%s+", " ")),
    store = ok and store or {},
  }
end

---@param work string
---@param store table
---@return table  Key and entry of the store with the paths below `work` cut short.
local function short(work, store)
  local out = {}
  for key, entry in pairs(store) do
    local function cut(path)
      return path and (path:gsub(vim.pesc(t.path(work)) .. "/", ""))
    end
    out[cut(key)] = { root = cut(entry.root), cursor = entry.cursor, open = #entry.expanded }
  end
  return out
end

local got = leave(
  "tree",
  [[
die()
require("filetree.native.fs.list").list(dead, function() end)
vim.wait(200, function() return false end)
quit()]]
)
t.eq("a folder of the own tree is still being read: Neovim ends", got.ended, true)

-- More than the pipe takes: the thread is in the middle of its answer all the way to the end. Several
-- times, as it is a race who is done first, the thread or the process.
local codes = {}
for i = 1, 5 do
  codes[i] = leave(
    "amid" .. i,
    [[
require("filetree.util.dir_reader")._list = function()
  return "+\0" .. ("file/x\0"):rep(2000000)
end
require("filetree.util.dir_reader").scandir(work, function() end)
uv.sleep(300)
quit()]]
  ).ended
end
t.eq("a folder answers while Neovim ends: the exit code stays 0", codes, {
  true,
  true,
  true,
  true,
  true,
})

-- every thread there may be is on a folder that never answers, and more of them wait
got = leave(
  "many_dead",
  [[
die()
local reader = require("filetree.util.dir_reader")
reader.STALL_MS = 20
for i = 1, 40 do
  reader.scandir(dead .. "/" .. i, function() end)
end
vim.wait(5000, function() return #reader._workers >= reader.MAX_THREADS + reader.MAX_SPARE end, 5)
vim.notify("threads " .. #reader._workers)
quit()]]
)
t.eq(
  "as many threads as there may be hang: Neovim ends",
  { got.ended, got.said },
  { true, "threads 12" }
)

got = leave(
  "marker",
  [[
die()
local root = require("filetree.features.infra.project_root")
root.setup({ enabled = true, markers = { "*.rockspec" }, fallback = "parent" }, {})
root.LISTING_BUDGET_MS = 50
vim.fn.isdirectory = function() return 1 end
root.find(dead)
quit()]]
)
t.eq("a listing for the project root is still out: Neovim ends", got.ended, true)

got = leave(
  "alive_all",
  [[
stored(work .. "/other")
vim.cmd.edit(vim.fn.fnameescape(work .. "/alive/b.txt"))
session(tree(work .. "/alive"))
quit()]]
)
t.eq("nothing is dead: the tree is saved as ever, beside the others", {
  got.ended,
  got.said,
  short("alive_all", got.store),
}, {
  true,
  "",
  {
    alive = { root = "alive", cursor = 1, open = 1 },
    other = { cursor = 7, open = 0 },
  },
})

got = leave(
  "known",
  [[
stored(work .. "/other")
vim.cmd.edit(vim.fn.fnameescape(dead .. "/a.txt"))
session(tree(dead)).save()
stored(work .. "/other")
die()
quit()]]
)
t.eq("the project is known and dead: Neovim ends", got.ended, true)
t.eq("... and the tree is saved under it", { got.said, short("known", got.store) }, {
  "",
  { dead = { root = "dead", cursor = 1, open = 1 }, other = { cursor = 7, open = 0 } },
})

got = leave(
  "root",
  [[
vim.cmd.edit(vim.fn.fnameescape(work .. "/alive/b.txt"))
session(tree(dead))
die()
quit()]]
)
t.eq("only the folder the tree shows is dead: Neovim ends", got.ended, true)
t.eq(
  "... and the tree is saved, without the root that is not in the project",
  { got.said, short("root", got.store) },
  { "", { alive = { cursor = 1, open = 1 } } }
)

got = leave(
  "unknown",
  [[
stored(work .. "/other")
vim.cmd.edit(vim.fn.fnameescape(dead .. "/a.txt"))
session(tree(dead))
die()
quit()]]
)
t.eq("the project was never found out and is dead: Neovim ends", got.ended, true)
t.eq("... it says that nothing was saved", {
  got.said:find("Session not saved", 1, true) ~= nil,
  got.said:find("does not answer", 1, true) ~= nil,
}, { true, true })
t.eq("... and the store is as it was", short("unknown", got.store), {
  other = { cursor = 7, open = 0 },
})

got = leave(
  "store",
  [[
vim.fn.stdpath = function() return dead end
vim.cmd.edit(vim.fn.fnameescape(work .. "/alive/b.txt"))
session(tree(work .. "/alive"))
die()
quit()]]
)
t.eq("the folder of the store is dead: Neovim ends and says so", {
  got.ended,
  got.said:find("Session not saved", 1, true) ~= nil,
}, { true, true })

got = leave(
  "late",
  [[
local adapter = tree(work .. "/alive")
adapter.name, adapter.redraw, adapter.is_open = "native", function() end, function() return true end
vim.cmd.edit(vim.fn.fnameescape(dead .. "/a.txt"))
require("filetree.features.ui.opened_sync").setup({ enabled = true, debounce_ms = 1 }, adapter)
vim.wait(100, function() return false end)
die()
vim.api.nvim_exec_autocmds("BufAdd", {})
uv.sleep(50)
quit()]]
)
t.eq("a redraw that was put off does not look at the folder any more", got.ended, true)

-- ── the way of Windows, on every system ──────────────────────────────────────
-- Shared memory and a timer instead of a pipe the loop reads (`dir_reader._shared`).

local SHARED = 'require("filetree.util.dir_reader")._shared = true\n'

got = leave("shared_tree", SHARED .. [[
die()
require("filetree.native.fs.list").list(dead, function() end)
vim.wait(200, function() return false end)
local pipes = 0
uv.walk(function(open)
  if open:get_type() == "pipe" then pipes = pipes + 1 end
end)
vim.notify("pipes " .. pipes)
quit()]])
t.eq(
  "shared memory: a folder is still being read, no pipe is out, and Neovim ends",
  { got.ended, got.said },
  { true, "pipes 0" }
)

-- far more than a piece: the thread waits for the loop to take one, which it never does again
got = leave("shared_amid", SHARED .. [[
require("filetree.util.dir_reader")._list = function()
  return "+\0" .. ("file/x\0"):rep(2000000)
end
require("filetree.util.dir_reader").scandir(work, function() end)
uv.sleep(300)
quit()]])
t.eq("shared memory: a long answer is under way while Neovim ends", got.ended, true)

-- the answer comes when the loop has run for the last time: nothing happens with it
for _, way in ipairs({ { "shared memory", SHARED }, { "polled pipe", "" } }) do
  if way[2] == "" and vim.fn.has("win32") == 1 then
    print("n/a  an answer after the loop, polled pipe (not the way of Windows)")
  else
    local name = "after_" .. (way[2] == "" and "pipe" or "shared")
    got = leave(name, way[2] .. [[
require("filetree.util.dir_reader")._list = function(path)
  vim.uv.sleep(300)
  local mark = assert(io.open(path .. "/answered", "w"))
  mark:close()
  return "+\0"
end
require("filetree.util.dir_reader").scandir(work, function() vim.notify("delivered") end)
vim.api.nvim_create_autocmd("VimLeave", { callback = function() uv.sleep(1500) end })
quit()]])
    t.eq(
      way[1] .. ": an answer after the end of the loop: given, and not looked at",
      { got.ended, uv.fs_stat(t.path(name .. "/answered")) ~= nil, got.said },
      { true, true, "" }
    )
  end
end

t.finish("quit_dead_folder_spec")
