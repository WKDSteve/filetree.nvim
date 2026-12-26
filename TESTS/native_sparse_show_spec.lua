-- TESTS/native_sparse_show_spec.lua -- `<CR>` on a file a sparse checkout leaves out shows it as it is in HEAD, in
-- a buffer nobody can save as the file, and starts no program the repository names. Real git, throwaway repositories.
--
--   nvim --clean --headless -u NONE -l TESTS/native_sparse_show_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local t = dofile(here .. "/fake_tree.lua")
local r = dofile(here .. "/sparse_repo.lua")(t)
local native = require("filetree.native")
local windows = vim.fn.has("win32") == 1

local POINTER = "version https://git-lfs.github.com/spec/v1\noid sha256:"
  .. ("a"):rep(64)
  .. "\nsize 5242880\n"
local files = {
  ["keep/x"] = "X",
  ["off/code.lua"] = "-- vim: set ft=sh :\nreturn 1\n",
  ["off/dos.txt"] = "one\r\ntwo\r\n",
  ["off/latin.txt"] = "caf\233\n",
  ["off/empty"] = "",
  ["off/binary"] = "a\0b",
  ["off/large"] = ("x"):rep(3000),
  ["off/pointer.bin"] = POINTER,
  ["off/-dash [a] ü.txt"] = "odd",
}
if not windows then files["off/st*r\nline"] = "odder" end
r.repo("a", files)
if not windows then assert(vim.uv.fs_symlink("../keep/x", t.path("a/off/link"))) end
r.repo("sub", { ["s"] = "S" })
r.git("a", "-c", "protocol.file.allow=always", "submodule", "add", "-q", t.path("sub"), "off/mod")
r.write("a/.gitattributes", "* filter=trap diff=trap\n*.lua text\n")
r.git("a", "add", "-A")
r.git("a", "commit", "-q", "-m", "second")
r.git("a", "sparse-checkout", "set", "--no-cone", "/keep/", "/.git*")
-- git leaves a submodule that is checked out where it is
vim.fn.delete(t.path("a/off"), "rf")
-- every program a repository can name for reading: each would leave a file behind
local trap = ("touch %s; cat"):format(vim.fn.shellescape(t.path("trapped")))
for _, name in ipairs({
  "filter.trap.smudge",
  "filter.trap.clean",
  "filter.trap.process",
  "diff.trap.textconv",
  "diff.trap.command",
  "core.fsmonitor",
  "core.pager",
}) do
  r.git("a", "config", name, trap)
end
os.remove(t.path("trapped"))

local view
---An empty editor window and the tree beside it, the hidden folder open.
local function fresh()
  native.reset()
  vim.cmd("silent! only")
  vim.cmd("enew!")
  vim.wo.winfixbuf = false
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if b ~= vim.api.nvim_get_current_buf() then vim.api.nvim_buf_delete(b, { force = true }) end
  end
  r.setup({ sparse_checkout = { max_kb = 2 } })
  view = r.tree("a", "~off/")
  r.at(view, "~off/")
  r.press("l")
end
fresh()

---Press `<CR>` on a row and wait for a buffer or for a message.
local function open(row)
  r.at(view, row)
  t.said = {}
  local before = vim.api.nvim_get_current_buf()
  r.press("<CR>")
  r.wait(function()
    return #t.said > 0 or vim.api.nvim_get_current_buf() ~= before
  end)
  return vim.api.nvim_get_current_buf()
end
local function lines()
  return vim.api.nvim_buf_get_lines(0, 0, -1, false)
end

-- ── a text ────────────────────────────────────────────────────────────────────

local buf = open("~code.lua")
t.eq("its text in HEAD", lines(), { "-- vim: set ft=sh :", "return 1" })
t.eq("... as its own filetype, a modeline in it counts for nothing", vim.bo.filetype, "lua")
t.eq(
  "... read-only",
  { vim.bo.readonly, vim.bo.modifiable, vim.bo.modified },
  { true, false, false }
)
t.eq(
  "... it is not the buffer of the file",
  vim.api.nvim_buf_get_name(buf):find("^filetree%-hidden://") ~= nil,
  true
)
t.eq("... and the tree stays open", view:is_open(), true)

open("~dos.txt")
t.eq("a file with CRLF", { lines(), vim.bo.fileformat }, { { "one", "two" }, "dos" })
open("~latin.txt")
t.eq("no UTF-8: read as latin1", lines(), { "café" })
open("~empty")
t.eq("an empty file", { lines(), t.said }, { { "" }, {} })
open("~-dash [a] ü.txt")
t.eq("a name with everything", lines(), { "odd" })
if not windows then
  open("~st*r\nline")
  t.eq("... and with a line break", lines(), { "odder" })
end
t.eq("again: the same buffer", open("~code.lua"), buf)
local shown_in = vim.api.nvim_get_current_win()
vim.cmd("leftabove new")
vim.api.nvim_set_current_win(shown_in)
open("~dos.txt")
t.eq(
  "the window that shows one is where the next one opens",
  vim.api.nvim_get_current_win(),
  shown_in
)
fresh()
open("~code.lua")
shown_in = vim.api.nvim_get_current_win()
t.eq(
  "... for the features, too",
  require("filetree.util.buffer").find_editor_win(view.win),
  shown_in
)
view:expand(t.path("a/keep"))
open("x")
t.eq(
  "... and a file from the disk",
  { vim.api.nvim_get_current_win(), lines(), #vim.api.nvim_list_wins() },
  {
    shown_in,
    { "X" },
    2,
  }
)
fresh()

-- ── it cannot be saved as the file ────────────────────────────────────────────

local real = t.path("a/off/code.lua")
local esc = vim.fn.fnameescape(real)
for _, cmd in ipairs({
  "write",
  "write!",
  "wall!",
  "write " .. esc,
  "write! " .. esc,
  "1,1write! " .. esc,
  "write! >> " .. esc,
  "saveas! " .. esc,
  "file " .. esc .. " | write!",
  "set buftype= | write!",
  "xit!",
}) do
  if open("~code.lua") == view.buf then error("the file is not shown") end
  vim.fn.mkdir(t.path("a/off"))
  pcall(vim.cmd, cmd)
  t.eq(
    ":" .. cmd:gsub(vim.pesc(esc), "<file>") .. " writes nothing",
    vim.fn.readdir(t.path("a/off")),
    {}
  )
  vim.fn.delete(t.path("a/off"), "rf")
  fresh()
end

-- ── what is no text to look at ────────────────────────────────────────────────

local function said(row)
  local before = #vim.api.nvim_list_bufs()
  open(row)
  return { t.said[1], #vim.api.nvim_list_bufs() - before }
end
local function starts(what, row, text)
  local got = said(row)
  t.eq(what, { (got[1] or ""):find(text, 1, true) ~= nil and text or got[1], got[2] }, { text, 0 })
end
starts("a binary file", "~binary", "off/binary is binary (3 bytes) and is not shown")
starts(
  "one over the limit",
  "~large",
  "off/large has 2.9 KB and is not shown (native.sparse_checkout.max_kb = 2)"
)
starts("a submodule", "~mod", "off/mod is a submodule, at commit ")
if not windows then starts("a symlink", "~link", "off/link is a symbolic link to ../keep/x") end
open("~pointer.bin")
r.wait(function()
  return #t.said > 0
end)
t.eq(
  "an LFS pointer is shown, and said to be one",
  { lines()[1], t.heard("the pointer, the content (5.0 MB)") },
  {
    "version https://git-lfs.github.com/spec/v1",
    true,
  }
)

t.eq("none of the programs of the repository ran", vim.uv.fs_stat(t.path("trapped")), nil)

-- ── not there to be read ──────────────────────────────────────────────────────

-- a blob that is not on this machine is not fetched: the remote names a program, too
local blob = vim.trim(r.git("a", "rev-parse", "HEAD:off/code.lua"))
r.git("a", "config", "remote.origin.url", "ext::sh -c touch% " .. t.path("trapped"))
r.git("a", "config", "remote.origin.promisor", "true")
r.git("a", "config", "remote.origin.partialclonefilter", "blob:none")
r.git("a", "config", "protocol.ext.allow", "always")
r.git("a", "config", "core.repositoryformatversion", "1")
r.git("a", "config", "extensions.partialClone", "origin")
local object = t.path("a/.git/objects/" .. blob:sub(1, 2) .. "/" .. blob:sub(3))
-- git writes its objects read-only, and Windows does not remove such a file
assert(vim.uv.fs_chmod(object, 420))
assert(os.remove(object))
open("~code.lua")
t.eq("a partial clone without the blob: said", #t.said > 0, true)
t.eq("... nothing was fetched", vim.uv.fs_stat(t.path("trapped")), nil)

-- added, never committed
r.write("a/off/new", "NEW")
r.git("a", "add", "--sparse", "off/new")
r.git("a", "update-index", "--skip-worktree", "off/new")
vim.fn.delete(t.path("a/off"), "rf")
view:refresh()
r.wait(function()
  return r.line(view, "~new") ~= nil
end)
starts("a file that is only staged", "~new", "off/new is not in HEAD yet")

-- the answer to the first of two comes last
local git = require("filetree.native.sparse.git")
local real_run, held = git.run, nil
git.run = function(top, args, opts, cb)
  return real_run(top, args, opts, function(res)
    if not held then
      held = function()
        cb(res)
      end
    else
      cb(res)
    end
  end)
end
r.at(view, "~dos.txt")
r.press("<CR>")
r.wait(function()
  return held ~= nil
end)
r.at(view, "~latin.txt")
r.press("<CR>")
r.wait(function()
  return lines()[1] == "café"
end)
held()
vim.wait(200)
t.eq("a late answer does not take the window of the next one", lines(), { "café" })
git.run = real_run

native.reset()
vim.cmd.cd("/")
t.finish("native_sparse_show_spec")
