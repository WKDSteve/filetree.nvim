-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil
-- TESTS/smart_create_refused_spec.lua -- `a` where nothing can be created: the reason is said, nothing raises and no
-- buffer is opened for it. Also the folders `M` and a template make, and `~/` in the prompt.
--
--   nvim --clean --headless -u NONE -l TESTS/smart_create_refused_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
dofile(here .. "/fake_clipboard.lua")
local t = dofile(here .. "/fake_tree.lua")

local answer
package.loaded["ui.kit"] = {
  input = function(opts)
    opts.on_submit(answer)
  end,
}
local smart_create = require("filetree.features.fileops.smart_create")
smart_create.setup({ enabled = true, keymap = false }, t.adapter)

---Type `text` at the folder `rel`.
---@return boolean ran
---@return string said
local function create(rel, text)
  t.at(rel)
  t.said, answer = {}, text
  local ran, err = pcall(smart_create.create)
  return ran, ran and table.concat(t.said, "|") or tostring(err)
end

t.put("p/file", { "F" })
local editor = vim.api.nvim_get_current_buf()

local cases = {
  { "a folder below a file", "p", "file/new/", "Not created: " },
  { "a file below a file", "p", "file/new", "Not created: " },
}
local posix = vim.fn.has("win32") == 0
if posix then
  cases[#cases + 1] = { "a name that is too long", "p", ("z"):rep(300), "name too long" }
end
local locked = posix and vim.uv.getuid() ~= 0
if locked then
  vim.fn.mkdir(t.path("p/locked"), "p")
  vim.fn.mkdir(t.path("p/readonly"), "p")
  assert(vim.uv.fs_chmod(t.path("p/locked"), 0))
  assert(vim.uv.fs_chmod(t.path("p/readonly"), tonumber("555", 8)))
  cases[#cases + 1] = { "a file in a locked folder", "p/locked", "x", "permission" }
  cases[#cases + 1] = { "a folder in a locked folder", "p/locked", "x/", "permission" }
  cases[#cases + 1] = { "a file in a read-only folder", "p/readonly", "x", "permission" }
end
for _, case in ipairs(cases) do
  local ran, said = create(case[2], case[3])
  t.eq(case[1] .. ": nothing is raised", ran, true)
  t.eq(case[1] .. ": the reason is said", said:find(case[4], 1, true) ~= nil or said, true)
  t.eq(case[1] .. ": no swap file is blamed", said:find("swap file", 1, true), nil)
  t.eq(case[1] .. ": the editor shows what it did", vim.api.nvim_get_current_buf(), editor)
end
if locked then
  assert(vim.uv.fs_chmod(t.path("p/locked"), 448))
  assert(vim.uv.fs_chmod(t.path("p/readonly"), 448))
end

-- ── the folder a move makes ───────────────────────────────────────────────────

t.put("m/a", { "A" })
local move = require("filetree.features.fileops.move")
move.setup({ enabled = true, keymap = false }, t.adapter)
t.at("m/a")
t.said, t.answer = {}, "Create"
local ran = pcall(move.move, t.path("p/file/deep/a"))
vim.wait(1000, function()
  return t.heard("Nothing moved")
end, 5)
t.eq("a move into a folder that cannot be made: not raised", ran, true)
t.eq("... the reason is said", t.heard("Nothing moved"), true)
t.eq("... the file stays", t.cat("m/a"), "A")

-- ── ~ ─────────────────────────────────────────────────────────────────────────

vim.fn.mkdir(t.path("home"), "p")
vim.env.HOME = t.path("home")
vim.env.USERPROFILE = t.path("home")
create("p", "~/note.txt")
t.eq("~/ is the home folder", t.cat("home/note.txt"), "")
t.eq("... and no folder in the tree", vim.uv.fs_stat(t.path("p/~")), nil)
create("p", "./~/note.txt")
t.eq("... which ./~/ still makes", t.cat("p/~/note.txt"), "")

t.finish("smart_create_refused_spec")
