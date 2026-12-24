-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/cwd_sync_project_spec.lua -- cwd_sync and a file of another project: the cwd goes there, the open
-- tree keeps its root while `auto_reveal.follow_root` is unset. Inside one project and with `follow_root = true`
-- the root goes along as ever; with `false` an open tree keeps it for every file.
--
--   nvim --clean --headless -u NONE -l TESTS/cwd_sync_project_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local T = dofile(here .. "/native_drive.lua")({
  name = "cwd_sync_project_spec",
  setup = { native = { watch = false } },
  features = {
    file_watcher = { enabled = false },
    auto_reveal = { enabled = true, debounce_ms = 10 },
    no_name_guard = { enabled = false },
    cwd_sync = { enabled = true, debounce_ms = 10 },
  },
  files = { "docs/guide.md", "lua/a.lua", "inner/x.md", "README.md" },
})
local eq, ok, dir = T.eq, T.ok, T.dir
local api = vim.api
local native = require("filetree.native")
local cwd_sync = T.filetree.feature("cwd_sync")
local features = require("filetree.config").get().features
vim.fn.mkdir(dir .. "/.git", "p")
vim.fn.mkdir(dir .. "/inner/.git", "p")
local other = dir .. "_other"
vim.fn.mkdir(other .. "/.git", "p")
vim.fn.writefile({ "x" }, other .. "/x.md")

local function cwd()
  return T.norm(vim.fn.getcwd())
end
local view
---Tree and cwd on `root`, the cursor in the editor window with the README, no pause running.
local function start(root)
  T.tree()
  view = native.current()
  T.adapter.set_root(root)
  api.nvim_set_current_win(T.editor_win)
  T.settle(600) -- auto_reveal holds still that long after the tree was entered
  vim.cmd.cd(vim.fn.fnameescape(root))
  cwd_sync.pause(0)
end
---Enter `path` and wait until the cwd is `want`; what cwd and tree root are a moment later.
local function enter(path, want)
  vim.cmd("edit " .. vim.fn.fnameescape(path))
  T.wait(function()
    return cwd() == want
  end)
  T.settle(200)
  return { cwd(), view.root }
end

start(dir)
eq("another project: the cwd goes there, the tree stays", enter(other .. "/x.md", T.norm(other)), {
  T.norm(other),
  dir,
})
-- entered once more after a `:cd` by hand: the file was dealt with, as with a tree that followed
vim.cmd.cd(vim.fn.fnameescape(dir))
vim.cmd("doautocmd BufEnter")
T.settle(200)
eq("... entered again: a cwd changed by hand is left alone", { cwd(), view.root }, { dir, dir })
require("filetree.features.nav.auto_reveal").reveal_current()
ok(
  "... :Filetree reveal takes the tree there",
  T.wait(function()
    return view.root == T.norm(other)
  end)
)

start(dir .. "/docs")
eq(
  "the tree on a sub folder, a file of the same project beside it: the root goes along",
  enter(dir .. "/lua/a.lua", dir),
  { dir, dir }
)

start(dir)
eq("a project inside the tree is followed", enter(dir .. "/inner/x.md", dir .. "/inner"), {
  dir .. "/inner",
  dir .. "/inner",
})

features.auto_reveal.follow_root = true
start(dir)
eq("follow_root = true: the tree goes along", enter(other .. "/x.md", T.norm(other)), {
  T.norm(other),
  T.norm(other),
})

features.auto_reveal.follow_root = false
start(dir)
eq("follow_root = false: another project, the tree stays", enter(other .. "/x.md", T.norm(other)), {
  T.norm(other),
  dir,
})
start(dir)
eq(
  "... a project inside the tree: only the cwd goes there",
  enter(dir .. "/inner/x.md", dir .. "/inner"),
  { dir .. "/inner", dir }
)
ok(
  "... the file is revealed in the tree as it is",
  T.adapter.get_node_line(dir .. "/inner/x.md") ~= nil
)
start(dir .. "/docs")
eq(
  "... a file beside the sub folder shown",
  enter(dir .. "/lua/a.lua", dir),
  { dir, dir .. "/docs" }
)
features.auto_reveal.follow_root = nil

vim.cmd.cd(vim.fn.fnameescape(dir))
vim.fn.delete(other, "rf")
eq("nothing at warning level in the whole run", T.loud(), {})
T.finish()
