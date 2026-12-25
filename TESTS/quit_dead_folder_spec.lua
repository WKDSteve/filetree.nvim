---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/quit_dead_folder_spec.lua -- Neovim ends although a folder does not answer (a network drive that
-- is gone).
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
  reader._list = sleeper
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

t.finish("quit_dead_folder_spec")
