-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, duplicate-set-field
-- TESTS/killed_tool_spec.lua -- a tool ended by a signal (the OOM killer) has not done its job.
--
-- vim.system reports it as `code = 0, signal = 9` with the output up to that point, so half a zip was
-- "created", a file still in place "trashed", half a file list searched for references as if it were
-- all of them. Every tool here is a real process: a shell that does a part of the work and kills itself.
--
--   nvim --clean --headless -u NONE -l TESTS/killed_tool_spec.lua

-- argv as the plugin names it, not the full path it starts: that is planted_program_spec.lua's business
package.loaded["filetree.util.start_argv"] = nil
package.preload["filetree.util.start_argv"] = function()
  return function(argv)
    return argv
  end
end

if vim.fn.has("win32") == 1 then
  print("n/a  no signals on Windows: a process that is ended has an exit code")
  vim.cmd("qa!")
  return
end

local this = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(this, ":p:h:h")
vim.opt.rtp:prepend(root)
for _, dep in ipairs({ { "LIB_NVIM_DIR", "lib.nvim", "lib" }, { "UI_NVIM_DIR", "ui.nvim", "ui" } }) do
  for _, dir in ipairs({
    vim.env[dep[1]] or "",
    vim.fn.fnamemodify(root, ":h") .. "/" .. dep[2],
    vim.fn.stdpath("data") .. "/lazy/" .. dep[2],
  }) do
    if dir ~= "" and vim.fn.isdirectory(dir .. "/lua/" .. dep[3]) == 1 then
      vim.opt.rtp:prepend(vim.fs.normalize(dir))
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
    print(("  FAIL %s  -- got %s, want %s"):format(name, vim.inspect(got), vim.inspect(want)))
  end
end

local work = vim.fn.tempname()
vim.fn.mkdir(work, "p")
work = vim.fs.normalize(assert(vim.uv.fs_realpath(work)))
local first, second = work .. "/first.md", work .. "/second.md"
vim.fn.writefile({ "[t](target.md)" }, first)
vim.fn.writefile({ "[t](target.md)" }, second)

local said = {}
vim.notify = function(msg)
  said[#said + 1] = tostring(msg)
end

-- `dying[tool]`: what the shell does in its place before it kills itself.
local dying = {}
local real_system, real_executable = vim.system, vim.fn.executable
vim.system = function(cmd, opts, on_exit)
  local body = dying[vim.fs.basename(cmd[1])]
  if body then cmd = { "sh", "-c", body .. "\nkill -9 $$" } end
  return real_system(cmd, opts, on_exit)
end
vim.fn.executable = function(name)
  return dying[name] and 1 or real_executable(name)
end

---Wait for the arguments `start` hands its callback.
local function result_of(start)
  local got
  start(function(...)
    got = { ... }
  end)
  vim.wait(10000, function()
    return got ~= nil
  end, 10)
  return got or {}
end

-- ── trash: the file is still there ────────────────────────────────────────────

if vim.fn.has("mac") == 0 then
  dying = { gio = ":" }
  local sent = result_of(function(cb)
    require("filetree.features.fileops.trash.platform").send(first, cb)
  end)[1]
  eq("trash: a killed gio has not trashed the file", sent.ok, false)
  eq("trash: ... and the reason is told", sent.err, "gio trash failed")
end

-- ── undo of a delete ──────────────────────────────────────────────────────────

dying = { mv = ":" }
local moved = result_of(function(cb)
  require("filetree.features.fileops.trash.undo")._run({ "mv", first, second }, cb)
end)
eq("undo: a killed mv has not restored the file", moved[1], false)
eq("undo: ... and the reason is told", moved[2], "mv was stopped by signal 9")

-- lib.nvim gives a killed process as `ok, code 0` or, newer, as `not ok, code 128 + signal`
local real_runner = package.loaded["lib.nvim.cross.run_argv"]
for _, answer in ipairs({ { true, "", 0, "", 9 }, { false, "", 137, "", 9 } }) do
  package.loaded["lib.nvim.cross.run_argv"] = {
    run_async_captured = function(_, on_done)
      on_done(unpack(answer))
    end,
  }
  local told = result_of(function(cb)
    require("filetree.features.fileops.trash.undo")._run({ "mv", first, second }, cb)
  end)
  eq(("undo: ... also when lib.nvim says code %d"):format(answer[3]), told, {
    false,
    "mv was stopped by signal 9",
    137,
  })
end
package.loaded["lib.nvim.cross.run_argv"] = real_runner

-- ── compress: half an archive ─────────────────────────────────────────────────

local zip = first .. ".zip"
dying = { zip = "echo half > '" .. zip .. "'" }
local compress = require("filetree.features.system.compress")
compress.setup({ enabled = true }, {
  get_current_node = function()
    return { path = first, type = "file" }
  end,
  refresh = function() end,
})
compress.compress()
vim.wait(10000, function()
  return #said > 0
end, 10)
eq(
  "compress: a killed zip is reported",
  said[#said]:find("killed by signal 9", 1, true) ~= nil,
  true
)
eq("compress: ... and its half archive is gone", vim.uv.fs_stat(zip), nil)

-- ── references: half a list of files ──────────────────────────────────────────

local scan = require("filetree.refs.scan")
local cfg = { scan = { timeout_ms = 5000 } }
local function candidates()
  local files = result_of(function(cb)
    scan.candidates(work, { "target.md" }, { "md" }, cfg, cb)
  end)[1]
  table.sort(files)
  return files
end
dying = { rg = "echo '" .. first .. "'", git = "printf 'first.md\\0'" }
eq("refs: half a git listing is none", scan.git_listing(work, 5000), nil)
eq("refs: a killed rg and git leave no file out", candidates(), { first, second })

-- ── grep_in_dir: the matches it got to ────────────────────────────────────────

said = {}
dying = { rg = "echo '" .. first .. ":1:1:target'" }
require("filetree.features.search.grep_in_dir").grep(work, "target")
vim.wait(10000, function()
  return table.concat(said, " "):find("Found 1 match", 1, true) ~= nil
end, 10)
vim.wait(50)
eq(
  "grep_in_dir: a search that was cut short says so",
  table.concat(said, " "):find("matches are missing", 1, true) ~= nil,
  true
)

vim.system, vim.fn.executable = real_system, real_executable
vim.fn.delete(work, "rf")
print(("\nfiletree.nvim killed_tool_spec: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
  vim.cmd("cq")
else
  vim.cmd("qa!")
end
