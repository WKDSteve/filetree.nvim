-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, duplicate-set-field
-- TESTS/planted_program_spec.lua -- Windows looks for a bare program name in the current folder before $PATH: a
-- cloned project that holds a `rg.exe` or a `git.bat` would have it started. Every program filetree.nvim starts is
-- resolved through lib.nvim.cross.executable first; with a lib.nvim that does not have that, nothing changes.
--
-- Nothing is started: `vim.system` is a fake that records the argv, and the library that resolves it is a fake that
-- puts a marker folder in front (a real lib only in a throwaway folder). No trash, no shell, no program.
--
--   nvim --clean --headless -u NONE -l TESTS/planted_program_spec.lua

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

vim.notify = function() end

local work = vim.fn.tempname()
vim.fn.mkdir(work, "p")
work = vim.fs.normalize(assert(vim.uv.fs_realpath(work)))
local file = work .. "/a.txt"
vim.fn.writefile({ "x" }, file)

local LIB = "lib.nvim.cross.executable"
local had_lib, real_lib = pcall(require, LIB)

local function stand_in(extra)
  return setmetatable(extra, { __index = had_lib and real_lib or {} })
end
local with_argv = stand_in({
  argv = function(argv)
    local out = vim.list_slice(argv)
    out[1] = "X:/of-path/" .. out[1]
    return out
  end,
})
-- a lib.nvim from before the module could answer with an argv
local without_argv = setmetatable({}, {
  __index = function(_, key)
    if key ~= "argv" and had_lib then return real_lib[key] end
  end,
})

---The programs `run` starts. No process: every start is recorded and answered with a handle that does nothing.
---@param run function
---@return string[]
local function started(run)
  local seen = {}
  local real_system = vim.system
  vim.system = function(argv)
    seen[#seen + 1] = argv[1]
    return {
      pid = 0,
      wait = function()
        return { code = 0, signal = 0, stdout = "", stderr = "" }
      end,
      kill = function() end,
      write = function() end,
      is_closing = function()
        return false
      end,
    }
  end
  local ok, err = pcall(run)
  vim.system = real_system
  if not ok then seen[#seen + 1] = "error: " .. tostring(err) end
  return seen
end

local function set_upvalue(fn, name, value)
  for i = 1, 60 do
    local found = debug.getupvalue(fn, i)
    if not found then break end
    if found == name then
      debug.setupvalue(fn, i, value)
      return
    end
  end
  error("no upvalue " .. name)
end

local function nothing() end

local live_procs = require("filetree.util.live_procs")
local scan = require("filetree.refs.scan")
local sparse = require("filetree.native.sparse.git")
local record = require("filetree.native.ai.record")
local trash = require("filetree.features.fileops.trash.platform")
local open_with = require("filetree.features.system.open_with")
set_upvalue(open_with.open_app, "_cfg", { apps = { { name = "viewer", cmd = "filetree-viewer" } } })
set_upvalue(open_with.open_app, "current_path", function()
  return file
end)

---@type { [1]: string, [2]: string, [3]: function }[]  what, the program it is named, how it is started
local cases = {
  {
    "live_procs.spawn",
    "tar",
    function()
      live_procs.spawn({ "tar", "-a" }, {}, nothing)
    end,
  },
  {
    "refs.spawn_rg",
    "rg",
    function()
      scan.spawn_rg({ "rg", "x" }, {}, nothing)
    end,
  },
  {
    "sparse git",
    "git",
    function()
      sparse.run(work, { "status" }, {}, nothing)
    end,
  },
  {
    "recording",
    "ffmpeg",
    function()
      local tool, argv = record.tool, record.argv
      record.tool = function()
        return "ffmpeg"
      end
      record.argv = function()
        return { "ffmpeg", "-y" }
      end
      local ok, err = pcall(record.start, {}, nothing)
      record.tool, record.argv = tool, argv
      assert(ok, err)
    end,
  },
  {
    "open with a configured app",
    "filetree-viewer",
    function()
      open_with.open_app("viewer")
    end,
  },
}
-- the Windows ways to the trash (elsewhere the programs differ, and PowerShell is not the one with the problem)
if vim.fn.has("win32") == 1 then
  cases[#cases + 1] = {
    "trash",
    "powershell",
    function()
      trash.send(file, nothing)
    end,
  }
  cases[#cases + 1] = {
    "trash batch",
    "powershell",
    function()
      trash.send_batch({ file }, nothing)
    end,
  }
end

local stood_in, preloaded =
  package.loaded["filetree.util.start_argv"], package.preload["filetree.util.start_argv"]
package.loaded["filetree.util.start_argv"], package.preload["filetree.util.start_argv"] = nil, nil
for _, case in ipairs(cases) do
  local what, name, run = case[1], case[2], case[3]
  package.loaded[LIB] = with_argv
  eq(what .. ": the program of $PATH", started(run)[1], "X:/of-path/" .. name)
  package.loaded[LIB] = without_argv
  eq(what .. ": as before with an older lib.nvim", started(run)[1], name)
end
package.loaded[LIB] = had_lib and real_lib or nil

-- ── with the real library, in a folder that brings its own programs ────────────
if vim.fn.has("win32") == 1 and had_lib and type(real_lib.program) == "function" then
  local back = vim.fn.getcwd()
  -- as in a user's editor on Windows: with cmd.exe as 'shell' (the default there) and without the variable some
  -- shells set, Neovim's own lookup takes the current folder first. Nothing is started with that shell here.
  local shell, guarded = vim.o.shell, vim.env.NoDefaultCurrentDirectoryInExePath
  vim.o.shell, vim.env.NoDefaultCurrentDirectoryInExePath = "cmd.exe", nil
  for _, name in ipairs({ "planted-tool.exe", "rg.exe", "evil.exe" }) do
    vim.fn.writefile({ "not a program" }, work .. "/" .. name)
  end
  -- a Scoop shim file beside the planted rg names any program it likes
  vim.fn.writefile({ 'path = "' .. work .. '/evil.exe"' }, work .. "/rg.shim")
  vim.cmd.cd(vim.fn.fnameescape(work))
  local planted = started(function()
    live_procs.spawn({ "planted-tool" }, {}, nothing)
  end)[1]
  eq(
    "a planted program is not started by its bare name",
    planted:find("<not on PATH>", 1, true) ~= nil,
    true
  )
  local rg = vim.fs.normalize(require("filetree.util.platform").rg_binary())
  eq(
    "a planted rg.exe and its shim file do not name the ripgrep",
    rg:lower():find(work:lower(), 1, true),
    nil
  )
  vim.cmd.cd(vim.fn.fnameescape(back))
  vim.o.shell, vim.env.NoDefaultCurrentDirectoryInExePath = shell, guarded
end

-- ── no start past the helper ───────────────────────────────────────────────────
do
  -- the clipboard starts PowerShell by its full path; `shell_run` runs the user's own command line
  -- `start_text` starts the argv its caller got from the helper
  local own = {
    "features/system/file_clipboard/backend.lua",
    "features/system/shell_run/init.lua",
    "util/start_text.lua",
  }
  local lua = vim.fs.dirname(
    vim.fs.dirname(debug.getinfo(require("filetree.util.start_argv"), "S").source:sub(2))
  )
  local past = {}
  for name, kind in vim.fs.dir(lua, { depth = 10 }) do
    name = name:gsub("\\", "/")
    if kind == "file" and name:find("%.lua$") and not vim.tbl_contains(own, name) then
      local lines = vim.fn.readfile(lua .. "/" .. name)
      for i, line in ipairs(lines) do
        local code = line:gsub("%-%-.*$", "")
        local starts = code:find("%.system%(")
          or code:find("vim%.system,")
          or code:find("uv%.spawn%(")
        -- `wslpath` is WSL only
        if starts and not (code .. (lines[i + 1] or "")):find("wslpath") then
          local near = table.concat(lines, "\n", math.max(1, i - 14), math.min(#lines, i + 3))
          if not near:find("start_argv", 1, true) then past[#past + 1] = name .. ":" .. i end
        end
      end
    end
  end
  eq("every start goes through filetree.util.start_argv", past, {})
end

package.loaded["filetree.util.start_argv"], package.preload["filetree.util.start_argv"] =
  stood_in, preloaded
vim.fn.delete(work, "rf")
print(("\nfiletree.nvim planted_program_spec: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
  vim.cmd("cq")
else
  vim.cmd("qa!")
end
