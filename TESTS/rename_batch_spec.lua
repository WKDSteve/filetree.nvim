-- TESTS/rename_batch_spec.lua -- the batch rename: what is typed into its buffer is what happens on disk.
--
--   nvim --clean --headless -u NONE -l TESTS/rename_batch_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
require("filetree.refs").setup({ enabled = false })
local rename_batch = require("filetree.features.fileops.rename_batch")
rename_batch.setup({ enabled = true, use_safety = false, keymap = false }, t.adapter)

---Open the buffer for the nodes `rels`; its number and the lines below the head.
local function open(rels)
  t.said = {}
  t.nodes = vim.tbl_map(t.node_of, rels)
  rename_batch.open()
  local buf = vim.api.nvim_get_current_buf()
  return buf, vim.api.nvim_buf_get_lines(buf, 2, -1, false)
end

---Rename the nodes `rels` to `names` (nil: written as it is) and drop the buffer.
local function rename(rels, names)
  local buf = open(rels)
  if names then vim.api.nvim_buf_set_lines(buf, 2, -1, false, names) end
  vim.cmd("silent write")
  if vim.api.nvim_buf_is_valid(buf) then vim.api.nvim_buf_delete(buf, { force = true }) end
end

-- ── a name that is taken ──────────────────────────────────────────────────────

t.put("dup/one", { "1" })
t.put("dup/two", { "2" })
rename({ "dup/one", "dup/two" }, { "same", "same" })
t.eq("two lines with one name: nothing is renamed", t.ls("dup"), { "one", "two" })
t.eq("... and it is said", t.heard("same name"), true)
rename({ "dup/one", "dup/two" }, { "uno", "due" })
t.eq("two different names go through", { t.cat("dup/uno"), t.cat("dup/due") }, { "1", "2" })

if vim.fn.has("win32") == 0 then
  t.put("link/file", { "F" })
  assert(vim.uv.fs_symlink("nowhere", t.path("link/dangling")))
  rename({ "link/file" }, { "dangling" })
  t.eq("a dangling link holds its name", vim.uv.fs_readlink(t.path("link/dangling")), "nowhere")
end

-- somebody else takes the name while the reference scan runs
local refs = require("filetree.refs")
local real_prefetch = refs.prefetch
refs.prefetch = function(...)
  local handle = real_prefetch(...)
  return {
    await = function(cb)
      t.put("race/new", { "THEIRS" })
      handle.await(cb)
    end,
  }
end
t.put("race/old", { "MINE" })
rename({ "race/old" }, { "new" })
refs.prefetch = real_prefetch
t.eq(
  "a name taken since the check is not replaced",
  { t.cat("race/new"), t.cat("race/old") },
  { "THEIRS", "MINE" }
)

-- ── one line per item ─────────────────────────────────────────────────────────

t.put("s/keep", { "K" })
t.put("u/other", { "O" })
rename({ "s/keep", "u/other" }, { "other" })
t.eq(
  "a deleted line does not hand the names on",
  { t.ls("s"), t.ls("u") },
  { { "keep" }, { "other" } }
)
rename({ "s/keep", "u/other" }, { "", "another" })
t.eq(
  "an emptied line leaves its item alone",
  { t.ls("s"), t.ls("u") },
  { { "keep" }, { "another" } }
)
rename({ "s/keep", "u/another" }, { "kept", "other", "" })
t.eq("an empty line at the end is no item", { t.ls("s"), t.ls("u") }, { { "kept" }, { "other" } })

if vim.fn.has("win32") == 0 then
  t.put("blank/ name", { "B" })
  rename({ "blank/ name" })
  t.eq("a name with a blank in front, untouched, stays", t.ls("blank"), { " name" })
end

-- ── a folder and what lies in it ──────────────────────────────────────────────

t.put("deep/dir/x.md", { "X" })
t.put("deep/dir/z.md", { "Z" })
rename({ "deep/dir", "deep/dir/x.md", "deep/dir/z.md" }, { "ordner", "y.md", "z.md" })
t.eq("a folder and a file in it, both renamed", t.ls("deep/ordner"), { "y.md", "z.md" })
t.eq("... and nothing failed", t.heard("Failed"), false)

-- ── the buffer itself ─────────────────────────────────────────────────────────

t.put("buf/one", { "1" })
local first = open({ "buf/one" })
vim.api.nvim_buf_set_lines(first, 2, -1, false, { "typed" })
vim.cmd("wincmd p")
local wins = #vim.api.nvim_list_wins()
local ok, err = pcall(open, { "buf/one" })
t.eq("opened again: no error", ok or err, true)
t.eq("... the open one is shown, with its edits", {
  vim.api.nvim_get_current_buf(),
  vim.api.nvim_buf_get_lines(first, 2, -1, false),
}, { first, { "typed" } })
t.eq("... and no window is left behind", #vim.api.nvim_list_wins(), wins)
vim.api.nvim_buf_delete(first, { force = true })

-- `confirm = true`: asked from the `BufWriteCmd` of `:w`, after which Neovim goes back to the buffer's window
rename_batch.setup(
  { enabled = true, use_safety = false, keymap = false, confirm = true },
  t.adapter
)
t.put("ask/one", { "1" })
local asked = open({ "ask/one" })
vim.api.nvim_buf_set_lines(asked, 2, -1, false, { "two" })
vim.cmd("silent write")
local question
vim.wait(2000, function()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(win).relative ~= "" then question = win end
  end
  return question ~= nil
end, 5)
t.eq("confirm: the question has the focus", vim.api.nvim_get_current_win(), question)
t.eq("... and nothing is renamed before the answer", t.ls("ask"), { "one" })
if question then vim.api.nvim_win_close(question, true) end
if vim.api.nvim_buf_is_valid(asked) then vim.api.nvim_buf_delete(asked, { force = true }) end
rename_batch.setup({ enabled = true, use_safety = false, keymap = false }, t.adapter)

if vim.fn.has("win32") == 0 then
  t.put("nl/plain", { "" })
  t.put("nl/two\nlines", { "" })
  local opened, lines = select(2, pcall(open, { "nl/plain", "nl/two\nlines" }))
  t.eq("a name with a line break is left out", lines, { "plain" })
  if type(opened) == "number" then vim.api.nvim_buf_delete(opened, { force = true }) end
end

-- the question about the references is answered after the buffer was closed
local real_handle, finish = refs.handle_result, nil
refs.handle_result = function(_, _, _, done)
  finish = done
end
rename({ "buf/one" }, { "uno" })
refs.handle_result = real_handle
ok, err = pcall(finish, 0)
t.eq("the buffer is gone when the references are done: no error", ok or err, true)

-- ── dropping it ───────────────────────────────────────────────────────────────

local untouched = open({ "dup/uno" })
t.eq("just opened, it has no changes", vim.bo[untouched].modified, false)
ok, err = pcall(vim.cmd.bdelete)
t.eq("... and `:bd` drops it", ok or err, true)
local typed_in = open({ "dup/uno" })
t.eq(
  "the head names the way out that also works with changes",
  vim.api.nvim_buf_get_lines(typed_in, 0, 1, false)[1]:find(":bd!", 1, true) ~= nil,
  true
)
t.eq("... the message too", t.heard(":bd!"), true)
vim.api.nvim_buf_set_lines(typed_in, 2, -1, false, { "tres" })
ok, err = pcall(vim.cmd, "bdelete!")
t.eq("... it does, and nothing is renamed", { ok or err, t.cat("dup/uno") }, { true, "1" })

t.finish("rename_batch_spec")
