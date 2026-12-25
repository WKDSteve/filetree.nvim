-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/cwd_mode_slow_root_spec.lua -- cwd_mode `nearest` finds `*.rockspec` by listing folders. While
-- a slow one has not answered the root is a guess: cwd and pin stay, and entering the same file again
-- follows the real root. The slowness is a gate in front of `uv.fs_scandir`; no network.
--
--   nvim --clean --headless -u NONE -l TESTS/cwd_mode_slow_root_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local T = dofile(here .. "/native_drive.lua")({
  name = "cwd_mode_slow_root_spec",
  setup = { native = { watch = false } },
  features = {
    file_watcher = { enabled = false },
    auto_reveal = { enabled = false },
    no_name_guard = { enabled = false },
    cwd_sync = { enabled = true, debounce_ms = 10 },
    cwd_mode = { enabled = true },
  },
  files = { "README.md" },
})
local eq, ok, dir = T.eq, T.ok, T.dir
local uv = vim.uv
local cwd_mode = T.filetree.feature("cwd_mode")
vim.fn.writefile({ "{}" }, dir .. "/package.json")
local slow = dir .. "_slow"
vim.fn.mkdir(slow .. "/sub", "p")
vim.fn.writefile({ "" }, slow .. "/a-1.0-1.rockspec")
vim.fn.writefile({ "x" }, slow .. "/sub/x.md")

local function cwd()
  return T.norm(vim.fn.getcwd())
end

T.tree()
vim.api.nvim_set_current_win(T.editor_win)
vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/README.md"))
T.settle(200)
cwd_mode.set_mode("nearest")
require("filetree.features.nav.cwd_sync").pause(0)
eq("nearest: the project of the first file", { cwd(), cwd_mode.pinned() }, { dir, dir })

local held = {} ---@type fun()[]
local real_scandir = uv.fs_scandir
uv.fs_scandir = function(path, callback)
  if not callback or not path:gsub("\\", "/"):match("_slow$") then
    return real_scandir(path, callback)
  end
  held[#held + 1] = function()
    real_scandir(path, callback)
  end
  return true
end

vim.cmd("edit " .. vim.fn.fnameescape(slow .. "/sub/x.md"))
ok(
  "the slow folder is asked",
  T.wait(function()
    return #held > 0
  end)
)
T.settle(500)
eq("a guess moves neither cwd nor pin", { cwd(), cwd_mode.pinned() }, { dir, dir })

uv.fs_scandir = real_scandir
for _, answer in ipairs(held) do
  answer()
end
T.settle(200)
vim.cmd("doautocmd BufEnter")
ok(
  "entered again: the cwd goes to the real root",
  T.wait(function()
    return cwd() == T.norm(slow)
  end)
)
eq("... and it is pinned", cwd_mode.pinned(), T.norm(slow))

vim.cmd.cd(vim.fn.fnameescape(dir))
vim.fn.delete(slow, "rf")
eq("nothing at warning level in the whole run", T.loud(), {})
T.finish()
