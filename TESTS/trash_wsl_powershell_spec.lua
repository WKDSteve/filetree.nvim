-- TESTS/trash_wsl_powershell_spec.lua -- the WSL trash starts `powershell.exe`, and a program that
-- cannot be started is reported instead of hanging the delete.
--
-- In WSL only `powershell.exe` is on PATH, not `powershell`: the trash spawned the short name,
-- vim.system threw ENOENT inside a scheduled callback and the trash callback never ran, so a delete
-- in WSL hung (found by TESTS/live/trash_linux.lua wsl on Arch under WSL). Platform and process are
-- doubles here; the real run is that live script.
--
--   nvim --clean --headless -u NONE -l TESTS/trash_wsl_powershell_spec.lua

local this = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(this, ":p:h:h")
vim.opt.rtp:prepend(root)
for _, dir in ipairs({
  vim.env.LIB_NVIM_DIR or "",
  vim.fn.fnamemodify(root, ":h") .. "/lib.nvim",
  vim.fn.stdpath("data") .. "/lazy/lib.nvim",
}) do
  if dir ~= "" and vim.fn.isdirectory(dir .. "/lua/lib") == 1 then
    vim.opt.rtp:prepend(vim.fs.normalize(dir))
    break
  end
end

local passed, failed = 0, 0
local function eq(name, got, want)
  if got == want then
    passed = passed + 1
    print("  ok   " .. name)
  else
    failed = failed + 1
    print(("  FAIL %s  -- got %s, want %s"):format(name, tostring(got), tostring(want)))
  end
end

-- WSL, with wslpath: the real detection is replaced, the rest of util.platform is the real one.
package.loaded["lib.nvim.cross.platform.is_wsl"] = function()
  return true
end
package.loaded["lib.nvim.cross.platform.is_windows"] = function()
  return false
end
package.loaded["filetree.util.platform"] = nil
local real_executable = vim.fn.executable
---@diagnostic disable-next-line: duplicate-set-field
vim.fn.executable = function(name)
  if name == "wslpath" then return 1 end
  return real_executable(name)
end

-- Processes: wslpath answers a Windows path; any other program is "not on PATH" unless named here.
local on_path = { wslpath = true, ["powershell.exe"] = true }
local started = {}
local wslpath_signal = 0
local real_system = vim.system
---@diagnostic disable-next-line: duplicate-set-field
vim.system = function(argv, _, on_exit)
  started[#started + 1] = argv[1]
  if not on_path[argv[1]] then
    error(("ENOENT: no such file or directory (cmd): '%s'"):format(argv[1]))
  end
  local stdout = argv[1] == "wslpath" and "C:\\Users\\x\\note.txt\n" or '[{"Ok":true}]'
  local signal = argv[1] == "wslpath" and wslpath_signal or 0
  on_exit({ code = 0, signal = signal, stdout = stdout, stderr = "" })
  return {}
end

local platform = require("filetree.features.fileops.trash.platform")
-- the item on the Windows drive: seen there by lib.nvim, which looks before it sends
local recycle_bin = require("lib.nvim.fs.trash.recycle_bin")
recycle_bin.drive_of = function()
  return "C"
end
local real_lstat = vim.uv.fs_lstat
---@diagnostic disable-next-line: duplicate-set-field
vim.uv.fs_lstat = function(path)
  if path:find("^/mnt/c/") then return { type = "file", size = 1, nlink = 1, ino = 1, dev = 1 } end
  return real_lstat(path)
end

---@param path string
---@return TrashResult?
local function send(path)
  local result
  local ok, err = pcall(platform.send, path, function(r)
    result = r
  end)
  if not ok then
    print("  send threw: " .. tostring(err))
    return nil
  end
  vim.wait(2000, function()
    return result ~= nil
  end, 10)
  return result
end

local res = send("/mnt/c/Users/x/note.txt")
eq("wsl: the delete answers", res ~= nil, true)
eq("wsl: the delete is reported ok", res and res.ok, true)
eq("wsl: the program started after wslpath is powershell.exe", started[2], "powershell.exe")

-- A wslpath ended by a signal has exit code 0 and maybe half a path: nothing is deleted by it.
wslpath_signal, started = 9, {}
res = send("/mnt/c/Users/x/note.txt")
wslpath_signal = 0
eq("killed wslpath: reported as failed", res and res.ok, false)
eq("killed wslpath: nothing is started with its path", #started, 1)

-- A program that cannot be started: the callback runs with an error naming it, no hang.
on_path["powershell.exe"] = nil
started = {}
res = send("/mnt/c/Users/x/note.txt")
eq("not startable: the delete still answers", res ~= nil, true)
eq("not startable: reported as failed", res and res.ok, false)
eq(
  "not startable: the error names the program",
  res ~= nil and tostring(res.err):find("powershell.exe", 1, true) ~= nil,
  true
)

-- A file of the Linux file system reaches Windows as a wsl.localhost network path, which has no
-- recycle bin: "send to recycle bin" deleted it for good. It goes to the Linux trash instead (here
-- neither gio nor trash-put, so the XDG `mv`), and Windows is not asked at all.
on_path = { mv = true }
started = {}
local real_exec2 = vim.fn.executable
---@diagnostic disable-next-line: duplicate-set-field
vim.fn.executable = function(name)
  if name == "gio" or name == "trash-put" then return 0 end
  return real_exec2(name)
end
-- the record of the item goes to a trash of the test, not to the user's
local real_data = vim.env.XDG_DATA_HOME
vim.env.XDG_DATA_HOME = vim.fn.tempname()
res = send("/home/x/note.txt")
vim.fn.delete(vim.env.XDG_DATA_HOME, "rf")
vim.env.XDG_DATA_HOME = real_data
vim.fn.executable = real_exec2
eq("linux side: the delete answers", res ~= nil, true)
eq("linux side: no wslpath, no PowerShell", started[1], "mv")
eq("linux side: one program only", #started, 1)
eq("windows side: /mnt/c is the Windows drive", platform.wsl_windows_side("/mnt/c/x"), true)
eq("windows side: /mnt/wsl is not", platform.wsl_windows_side("/mnt/wsl/x"), false)
eq("windows side: the home is not", platform.wsl_windows_side("/home/x"), false)

vim.system = real_system
print(("\nfiletree.nvim trash_wsl_powershell_spec: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
  vim.cmd("cq")
else
  vim.cmd("qa!")
end
