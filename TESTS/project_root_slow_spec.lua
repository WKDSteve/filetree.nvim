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
local requests = 0 -- listings asked of the slow folder
local answered = false

local real_scandir = uv.fs_scandir
---@diagnostic disable-next-line: duplicate-set-field
uv.fs_scandir = function(dir, callback)
  -- Folders above the test's own are left unlisted, so their size does not matter here.
  local ours = dir:sub(1, #work) == work
  if dir ~= slow then
    local handle = ours and real_scandir(dir) or nil
    if not callback then return handle end
    local timer = assert(uv.new_timer())
    timer:start(0, 0, function()
      timer:close()
      callback(nil, handle)
    end)
    return
  end
  requests = requests + 1
  if not callback then
    uv.sleep(SLOW_MS)
    return real_scandir(dir)
  end
  local timer = assert(uv.new_timer())
  timer:start(SLOW_MS, 0, function()
    timer:close()
    callback(nil, real_scandir(dir))
    answered = true
  end)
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
eq("... and does not ask the folder again", requests, 1)

found = timed_find(slow .. "/project/sub")
eq("a glob marker below the slow folder is found", found, slow .. "/project")

eq(
  "the listing arrives",
  vim.wait(5000, function()
    return answered
  end),
  true
)
found, ms = timed_find(opened)
eq("the late answer is used", found, slow)
eq("... without waiting", ms < 1000, true)
eq("... and without a second listing", requests, 1)
local again = timed_find(opened)
eq("... and the complete answer is cached", { again, requests }, { slow, 1 })

uv.fs_scandir = real_scandir
print(("%d passed, %d failed"):format(passed, failed))
vim.fn.delete(work, "rf")
if failed > 0 then os.exit(1) end
