-- TESTS/cwd_sync_teardown_spec.lua -- a teardown in the tick of the setup() leaves no reveal behind.
--
--   nvim --clean --headless -u NONE -l TESTS/cwd_sync_teardown_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local T = dofile(here .. "/native_drive.lua")({
  name = "cwd_sync_teardown_spec",
  setup = { native = { watch = false } },
  features = {
    file_watcher = { enabled = false },
    auto_reveal = { enabled = false },
    no_name_guard = { enabled = false },
    cwd_sync = { enabled = false },
  },
  files = { "sub/README.md" },
})

local cwd_sync = require("filetree.features.nav.cwd_sync")
local asked = 0
local adapter = {
  name = "fake",
  get_winid = function() end,
  get_root_path = function()
    asked = asked + 1
    return T.dir
  end,
  open_reveal = function()
    return true
  end,
}

vim.cmd("wincmd p")
vim.cmd("edit " .. vim.fn.fnameescape(T.dir .. "/sub/README.md"))
local cwd = vim.fn.getcwd()
vim.v.errmsg = ""
-- setup() syncs once on the next tick; a second setup() that switches the feature off comes before it
cwd_sync.setup({ enabled = true, debounce_ms = 10 }, adapter)
cwd_sync.teardown()
T.settle(200)
T.eq("nothing raised", vim.v.errmsg, "")
T.eq("the tree is not asked any more", asked, 0)
T.eq("the cwd stays", vim.fn.getcwd(), cwd)

T.finish()
