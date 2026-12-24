-- TESTS/project_root_slow_spec.lua -- a folder that takes long to list (a large one on a network
-- path) must not hold up the editor. The slowness is a stand-in for `uv.fs_scandir`; no network.
--
--   nvim --clean --headless -u NONE -l TESTS/project_root_slow_spec.lua

local this = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(this, ":p:h:h")
vim.opt.rtp:prepend(root)
for _, dep in ipairs({ "lib.nvim", "ui.nvim" }) do
  for _, candidate in ipairs({
    vim.env[dep:upper():gsub("%.", "_") .. "_DIR"] or "",
    vim.fn.fnamemodify(root, ":h") .. "/" .. dep,
    root .. "/.deps/" .. dep,
    vim.fn.stdpath("data") .. "/lazy/" .. dep,
  }) do
    if candidate ~= "" and vim.fn.isdirectory(candidate .. "/lua") == 1 then
      vim.opt.rtp:prepend(candidate)
      break
    end
  end
end

local passed, failed = 0, 0
local function eq(name, got, want)
  if vim.deep_equal(got, want) then
    passed = passed + 1
    print("  ok   " .. name)
  else
    failed = failed + 1
    print(("  FAIL %s  -- got %s want %s"):format(name, vim.inspect(got), vim.inspect(want)))
  end
end

local uv = vim.uv
local work = vim.fn.tempname()
vim.fn.mkdir(work, "p")
work = vim.fs.normalize(assert(uv.fs_realpath(work)), { expand_env = false })

---@param path string
local function touch(path)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = assert(io.open(path, "wb"))
  f:write("x\n")
  f:close()
end

local slow = work .. "/slow"
local opened = slow .. "/opened"
vim.fn.mkdir(opened, "p")
touch(slow .. "/big-1.0-1.rockspec")
touch(slow .. "/project/P-1.0-1.rockspec")
vim.fn.mkdir(slow .. "/project/sub", "p")

local SLOW_MS = 1500
local delays = { [slow] = SLOW_MS } -- folder -> how long its listing takes
local asked = {} -- folder -> listings asked of it
local pending = 0 -- slow listings that have not been answered yet
local refused = {} -- folder -> libuv does not take the request, and never calls back

local real_scandir = uv.fs_scandir
---@diagnostic disable-next-line: duplicate-set-field
uv.fs_scandir = function(dir, callback)
  asked[dir] = (asked[dir] or 0) + 1
  if refused[dir] then return nil, "ENOENT: refused" end
  -- Folders above the test's own are left unlisted, so their size does not matter here.
  local ours = dir:sub(1, #work) == work
  local delay = delays[dir]
  if not callback then
    if delay then uv.sleep(delay) end
    return ours and real_scandir(dir) or nil
  end
  if delay then pending = pending + 1 end
  local timer = assert(uv.new_timer())
  timer:start(delay or 0, 0, function()
    timer:close()
    callback(nil, ours and real_scandir(dir) or nil)
    if delay then pending = pending - 1 end
  end)
  return true -- libuv took the request
end

local project_root = require("filetree.features.infra.project_root")

---@param path string
---@return string found
---@return number ms
local function timed_find(path)
  local started = uv.hrtime()
  local found = project_root.find(path)
  return found, (uv.hrtime() - started) / 1e6
end

local found, ms = timed_find(opened)
eq("a slow parent is not waited for", ms < 1000, true)
eq("... and the folder itself stands in", found, opened)

ms = select(2, timed_find(opened))
eq("asking again does not wait again", ms < 150, true)
eq("... and does not ask the folder again", asked[slow], 1)

found = timed_find(slow .. "/project/sub")
eq("a glob marker below the slow folder is found", found, slow .. "/project")

eq(
  "the listing arrives",
  vim.wait(5000, function()
    return pending == 0
  end),
  true
)
found, ms = timed_find(opened)
eq("the late answer is used", found, slow)
eq("... without waiting", ms < 1000, true)
eq("... and without a second listing", asked[slow], 1)
local again = timed_find(opened)
eq("... and the complete answer is cached", { again, asked[slow] }, { slow, 1 })

-- ── two slow folders on one walk: each walk gets one of them, none is listed twice ──

local two = work .. "/two"
local upper = two .. "/upper"
local lower = upper .. "/lower"
vim.fn.mkdir(lower, "p")
touch(two .. "/T-1.0-1.rockspec")
delays[upper], delays[lower] = 600, 600

local lookups = 0
repeat
  lookups = lookups + 1
  found = timed_find(lower)
  vim.wait(5000, function()
    return pending == 0
  end)
until found == two or lookups == 6
eq("two slow folders: the root above them is found", { found, lookups <= 3 }, { two, true })
eq("... and neither was listed twice", { asked[upper], asked[lower] }, { 1, 1 })

-- ── a listing is kept only until a walk has seen every folder ──

project_root.setup({ enabled = true, cache = false }, {})
local fresh = work .. "/fresh"
local below = fresh .. "/below"
vim.fn.mkdir(below, "p")
touch(fresh .. "/F-1.0-1.rockspec")
eq("without a cache: the root", timed_find(below), fresh)
touch(below .. "/B-1.0-1.rockspec")
eq("... and a marker added since is seen", timed_find(below), below)

-- ── Ctrl-C during the wait: the walk asks no further slow folder ──

local held = work .. "/held"
local inner = held .. "/inner"
vim.fn.mkdir(inner, "p")
delays[held], delays[inner] = 600, 600

local real_wait = vim.wait
---@diagnostic disable-next-line: duplicate-set-field
vim.wait = function()
  return false, -2 -- what an interrupted wait returns
end
timed_find(inner)
vim.wait = real_wait
eq("an interrupted wait ends the waiting", { asked[inner], asked[held] }, { 1 })
vim.wait(5000, function()
  return pending == 0
end)

-- ── a listing libuv refuses is an answer, not one to wait for ──

local parent = work .. "/refusing"
local bad = parent .. "/bad"
vim.fn.mkdir(bad, "p")
touch(parent .. "/R-1.0-1.rockspec")
refused[bad] = true

found, ms = timed_find(bad)
eq("a refused listing: the root above is found", found, parent)
eq("... without waiting for it", ms < 150, true)

uv.fs_scandir = real_scandir
print(("%d passed, %d failed"):format(passed, failed))
vim.fn.delete(work, "rf")
if failed > 0 then os.exit(1) end
