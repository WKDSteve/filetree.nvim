-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields
-- TESTS/open_with_spec.lua -- "open with <app>" starts the configured command with its args and the
-- node's path appended (the system-default route went through lib.nvim cross.open_default; the
-- app route must keep its own spawn helper).
--
--   nvim --clean --headless -u NONE -l TESTS/open_with_spec.lua

-- argv as the plugin names it, not the full path it starts: that is planted_program_spec.lua's business
package.loaded["filetree.util.start_argv"] = nil
package.preload["filetree.util.start_argv"] = function()
  return function(argv)
    return argv
  end
end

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

local open_with = require("filetree.features.system.open_with")
local path = "/tmp/some file.txt"
open_with.setup({ enabled = true, apps = { { name = "Echo", cmd = "echo", args = { "a" } } } }, {
  get_current_node = function()
    return { path = path }
  end,
})

local real_system, spawned = vim.system, {}
local on_exit
vim.system = function(cmd, opts, exit)
  spawned[#spawned + 1] = { cmd = cmd, opts = opts }
  on_exit = exit
  return {}
end
local real_notify = vim.notify
local said = {}
vim.notify = function(msg)
  said[#said + 1] = msg
end

open_with.open_app("Echo")
said = {}
local function told(result)
  said = {}
  on_exit(result)
  vim.wait(50, function()
    return #said > 0
  end, 5)
  return table.concat(said, " ")
end
eq("an app that ends well says nothing", told({ code = 0, signal = 0 }), "")
eq(
  "an app a signal ended (code 0) is reported",
  told({ code = 0, signal = 11 }):find("signal 11", 1, true) ~= nil,
  true
)
eq("a failed app is reported", told({ code = 3, signal = 0 }):find("exit 3", 1, true) ~= nil, true)
vim.system, vim.notify = real_system, real_notify

eq("one process is started", #spawned, 1)
eq(
  "argv: the app, its args, then the path as one argument",
  spawned[1] and spawned[1].cmd,
  { "echo", "a", path }
)
eq("the process is detached", spawned[1] and spawned[1].opts.detach, true)

-- Windows: what is no .exe runs through cmd.exe, which reads the line again
do
  local real =
    { has = vim.fn.has, exepath = vim.fn.exepath, system = vim.system, notify = vim.notify }
  local where, windows, argvs, messages = "", true, {}, {}
  vim.fn.has = function(name)
    if name == "win32" then return windows and 1 or 0 end
    return real.has(name)
  end
  vim.fn.exepath = function()
    return where
  end
  vim.system = function(cmd)
    argvs[#argvs + 1] = cmd
    return {}
  end
  vim.notify = function(msg)
    messages[#messages + 1] = msg
  end
  local function start(program, name)
    where, path, argvs, messages = program, "C:\\dir\\" .. name, {}, {}
    open_with.open_app("Echo")
    return #argvs
  end
  local shim = "C:\\bin\\echo.CMD"
  for _, name in ipairs({ "a & b.txt", "a&b.txt", "a%b%.txt", "a^b.txt", "a!b.txt", "a(1).txt" }) do
    eq("windows: a batch file does not get " .. name, start(shim, name), 0)
    eq("windows: ... and one message says so", #messages, 1)
    eq("windows: an .exe gets " .. name, start("C:\\bin\\echo.exe", name), 1)
    eq("windows: ... as one argument", argvs[1][3], path)
  end
  for _, name in ipairs({ "plain.txt", "a b.txt", "a (1).txt", "ü, #1.txt" }) do
    eq("windows: a batch file gets " .. name, start(shim, name), 1)
  end
  eq(
    "windows: cmd.exe itself is no way around it",
    start("C:\\Windows\\System32\\cmd.exe", "a&b.txt"),
    0
  )
  windows = false
  eq("elsewhere every name is handed over", start("/usr/bin/echo", "a&b.txt"), 1)
  vim.fn.has, vim.fn.exepath, vim.system, vim.notify =
    real.has, real.exepath, real.system, real.notify
end

print(("\nfiletree.nvim open_with: %d passed, %d failed"):format(passed, failed))
vim.cmd(failed == 0 and "qa!" or "cq")
