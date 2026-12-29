-- TESTS/native_sparse_actions_spec.lua -- on an entry a sparse checkout leaves out every key, every command and
-- every function that acts on the node says so and does nothing: no file made, moved or removed, nothing staged,
-- marked or copied, no program started, no prompt. Also not in the working directory instead, where several
-- features go when there is no node. Real git, a throwaway repository.
--
--   nvim --clean --headless -u NONE -l TESTS/native_sparse_actions_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local t = dofile(here .. "/fake_tree.lua")
local r = dofile(here .. "/sparse_repo.lua")(t)
local commands = require("filetree.commands")
local features = require("filetree.native.action.features")

-- never the real clipboard
local clip = {}
vim.g.clipboard = {
  name = "spec",
  copy = {
    ["+"] = function(lines)
      clip[#clip + 1] = lines
    end,
    ["*"] = function(lines)
      clip[#clip + 1] = lines
    end,
  },
  paste = {
    ["+"] = function()
      return {}
    end,
    ["*"] = function()
      return {}
    end,
  },
}

r.repo("a", {
  ["keep/x.lua"] = "X",
  ["off/a.lua"] = "A",
  ["off/b.md"] = "B",
  ["off/deep/c"] = "C",
  ["top"] = "T",
})
r.git("a", "sparse-checkout", "set", "--cone", "keep")
vim.fn.mkdir(t.path("cwd"))
r.write("cwd/here.md", "H")
vim.cmd.cd(vim.fn.fnameescape(t.path("cwd")))

local ALL = {}
for _, area in ipairs(vim.fn.readdir(here .. "/../lua/filetree/features")) do
  local dir = here .. "/../lua/filetree/features/" .. area
  if vim.fn.isdirectory(dir) == 1 then
    for _, name in ipairs(vim.fn.readdir(dir)) do
      ALL[name] = { enabled = true }
    end
  end
end
for _, name in ipairs({
  -- they start git or watch on their own, whatever the cursor is on
  "git_status",
  "file_watcher",
  "auto_reveal",
  "cwd_sync",
  "watcher_quarantine",
  "handle_guard",
  "session",
  "size_info",
  -- takes what this script opens for something opened from the tree
  "close_on_open",
}) do
  ALL[name] = { enabled = false }
end
r.setup(nil, ALL)
local view = r.tree("a", "~off/")
r.at(view, "~off/")
r.press("l")
vim.cmd.cd(vim.fn.fnameescape(t.path("cwd")))
local marks = require("filetree.features.org.marks")
local staged = require("filetree.features.fileops.copy_move")

-- ── what must not happen ──────────────────────────────────────────────────────

local started = {}
local function record(where, name)
  where[name] = function(what)
    started[#started + 1] = name .. " " .. vim.inspect(what)
    return name == "system" and ""
      or {
        code = 1,
        stdout = "",
        stderr = "",
        wait = function()
          return { code = 1, stdout = "", stderr = "" }
        end,
        kill = function() end,
      }
  end
end
record(vim, "system")
record(vim.uv, "spawn")
record(vim.ui, "open")
record(vim.ui, "input")
record(vim.ui, "select")
for _, name in ipairs({ "system", "systemlist", "jobstart", "termopen" }) do
  record(vim.fn, name)
end

---Everything an action could have changed.
local function state()
  local files = {}
  for name, kind in vim.fs.dir(t.work, { depth = 6 }) do
    if not (name .. "/"):find("/.git/", 1, true) then
      files[#files + 1] = name .. (kind == "file" and "=" .. t.cat(name) or "/")
    end
  end
  table.sort(files)
  local marked = {}
  for _, path in ipairs(marks.get_marked()) do
    marked[#marked + 1] = path
  end
  return {
    files = files,
    index = t.cat("a/.git/index") and vim.fn.sha256(t.cat("a/.git/index")),
    rules = t.cat("a/.git/info/sparse-checkout"),
    cwd = vim.fn.getcwd(),
    root = view.root,
    windows = #vim.api.nvim_list_wins(),
    buffers = #vim.tbl_filter(vim.api.nvim_buf_is_loaded, vim.api.nvim_list_bufs()),
    current = vim.api.nvim_get_current_win(),
    mode = vim.api.nvim_get_mode().mode,
    marked = marked,
    unnamed = vim.fn.getreg('"'),
    clip = #clip,
    started = #started,
  }
end
local SENTENCE = "is not checked out (sparse checkout), so there is no file to work on"

---Run `fn` with the cursor on a hidden row; answers what it changed, and whether it said why not.
local function quiet(row, fn)
  r.at(view, row)
  t.said = {}
  local before = state()
  local ok, err = pcall(fn)
  vim.wait(10)
  local after, changed = state(), {}
  for key, value in pairs(before) do
    if not vim.deep_equal(value, after[key]) then changed[key] = after[key] end
  end
  if changed.started then changed.started = started[#started] end
  if not ok then changed.error = err end
  local said = 0
  for _, line in ipairs(t.said) do
    if tostring(line):find(SENTENCE, 1, true) then said = said + 1 end
  end
  -- back to where it was, so that one failure is one failure
  pcall(vim.cmd, "stopinsert")
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if #vim.api.nvim_list_wins() > before.windows and win ~= view.win and win ~= before.current then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
  return changed, said
end

-- ── the keys ──────────────────────────────────────────────────────────────────

local named = features.keys(view.buf)
local canon = require("filetree.util.key_conflicts").canon
local refused, wrong = 0, {}
-- a feature's key the tree has an answer for itself: it opens the folder, and shows the file
local OWN = { ["<CR>"] = true }
local ROWS = { "~off/", "~a.lua" }
for _, m in ipairs(vim.api.nvim_buf_get_keymap(view.buf, "n")) do
  local what = named[canon(m.lhs)]
  if
    what
    and not OWN[m.lhs]
    and not features.without_node(what.feature, what.action)
    and not m.lhs:find("Mouse")
  then
    for _, row in ipairs(ROWS) do
      local changed, said = quiet(row, function()
        r.press(m.lhs)
      end)
      if next(changed) or said ~= 1 then
        wrong[#wrong + 1] = { m.lhs, what.feature .. "." .. what.action, row, changed, said }
      end
    end
    refused = refused + 1
  end
end
t.eq("every key of a feature that needs the node is refused, once and with the reason", wrong, {})
t.eq("... and it was more than a few", refused > 50, true)

-- ── the commands ──────────────────────────────────────────────────────────────

-- the ones that ask for no node; a new command is in one of the two lists, or this spec says so
local FREE = [[
action ask breadcrumbs_update clipboard_clear clipboard_show collapse copymove_dry-run cwd_forget cwd_lock cwd_mode
cwd_scope cwd_status cwd_toggle cwd_unlock diff_close diff_marked filter_clear git_refresh handles health helper_build
helper_cancel hooks_clear hooks_events info_close keys marks_all marks_clear marks_show mdlink_marked mdrefs_cancel
mdrefs_confirm quickpick_cancel quickpick_cwd refs_moved refs_status refs_undo rename renamebatch_dry-run resize
reveal_pause reveal_resume safety_dry-run safety_list search_clear session_clear session_restore session_save
size_refresh sort_reverse source_debug source_next source_pick source_prev symlink_checkall symlink_repairall toggle
trash_dry-run trash_history trash_undo traverse_goto traverse_up watcher_enter watcher_exit]]
local free = {}
for word in FREE:gmatch("%S+") do
  free[(word:gsub("_", " "))] = true
end
commands.setup({})
local unknown = {}
wrong, refused = {}, 0
for _, path in ipairs(commands.command_paths()) do
  if not commands.on_node(path) then
    if not free[path] then unknown[#unknown + 1] = path end
  else
    if free[path] then unknown[#unknown + 1] = path .. " (both)" end
    for _, row in ipairs(ROWS) do
      local changed, said = quiet(row, function()
        vim.cmd("Filetree " .. path)
      end)
      if next(changed) or said ~= 1 then wrong[#wrong + 1] = { path, row, changed, said } end
    end
    refused = refused + 1
  end
end
t.eq("every command is known to need the node, or not to", unknown, {})
t.eq("every command that needs it is refused, once and with the reason", wrong, {})
t.eq("... and it was more than a few", refused > 30, true)
wrong = {}
for _, command in ipairs({
  "info",
  "mdlink",
  "symlink",
  "exec",
  "openas split x",
  "compress each x",
}) do
  local changed, said = quiet("~a.lua", function()
    vim.cmd("Filetree " .. command)
  end)
  if next(changed) or said ~= 1 then wrong[#wrong + 1] = { command, changed, said } end
end
t.eq("... the ones that are the first word alone, or have an argument", wrong, {})

-- ── the functions behind them, for a mapping or a menu of one's own ───────────

wrong = {}
for _, case in ipairs({
  { "fileops.smart_create", "create" },
  { "fileops.link_create", "create" },
  { "fileops.create_from_template", "open_current" },
  { "system.shell_run", "run" },
  { "nav.cwd_mode", "lock_here" },
  { "search.grep_in_dir", "grep" },
  { "search.grep_in_dir", "grep_pickers" },
  { "search.find_files", "find" },
  { "search.find_files", "find_dirs" },
  { "search.find_files", "find_pickers" },
  { "search.find_files", "find_telescope" },
}) do
  local fn = require("filetree.features." .. case[1])[case[2]]
  local changed, said = quiet("~a.lua", fn or function()
    error("no such function")
  end)
  if next(changed) or said ~= 1 then wrong[#wrong + 1] = { case, changed, said } end
end
t.eq("the functions that go on in the working directory are refused, too", wrong, {})
wrong = {}
for _, case in ipairs({
  { "fileops.copy_move", "stage_copy" },
  { "fileops.copy_move", "stage_cut" },
  { "fileops.link_create", "mark" },
  { "fileops.link_create", "delete" },
  { "fileops.move", "move" },
  { "fileops.smart_rename", "rename_current" },
  { "fileops.trash", "delete_current" },
  { "org.marks", "toggle_current" },
}) do
  local fn = require("filetree.features." .. case[1])[case[2]]
  local changed = quiet("~a.lua", fn or function()
    error("no such function")
  end)
  if next(changed) then wrong[#wrong + 1] = { case, changed } end
end
t.eq("the ones that stop without a node do nothing", wrong, {})
local report = require("filetree.refs.report")
for _, win in ipairs(vim.api.nvim_list_wins()) do
  if win ~= view.win then
    local buf = vim.fn.bufadd(t.path("cwd/here.md"))
    vim.bo[buf].buflisted = true
    vim.api.nvim_set_current_win(win)
    vim.api.nvim_set_current_buf(buf)
  end
end
t.eq("in the editor the report is on its file", report.resolve_target(nil), t.path("cwd/here.md"))
r.at(view, "~a.lua")
t.eq("no report on the references of another file", report.resolve_target(nil), nil)

-- ── something staged, something marked ────────────────────────────────────────

r.at(view, "top")
staged.stage_copy()
local changed, said = quiet("~off/", function()
  r.press("p")
end)
t.eq("a staged file is not pasted beside it", { changed, said }, { {}, 1 })
changed, said = quiet("~off/", staged.paste)
t.eq("... nor by the function", { changed, said }, { {}, 1 })
staged.clear()
local links = require("filetree.features.fileops.link_create")
r.at(view, "top")
links.mark()
changed, said = quiet("~off/", links.paste)
t.eq("... nor is a link to it", { changed, said }, { {}, 1 })

r.at(view, "~off/")
vim.cmd("normal! gg")
r.press("VGm")
local marked = {}
for line = 1, view.tree:count() do
  local node = view.tree:row(line).node
  if node.path and marks.is_marked(node.path) then marked[#marked + 1] = node.label end
end
table.sort(marked)
t.eq("a selection over it marks only what is there", vim.tbl_contains(marked, "top"), true)
t.eq("... nothing hidden", #vim.tbl_filter(function(path)
  return not vim.uv.fs_lstat(path)
end, marks.get_marked()), 0)
changed, said = quiet("~off/", function()
  r.press("d")
end)
t.eq("with something marked, a key on it still does nothing", { changed, said }, { {}, 1 })
marks.clear_all()

-- ── the menu ──────────────────────────────────────────────────────────────────

r.at(view, "~off/")
local names = {}
local function collect(entries)
  for _, entry in ipairs(entries) do
    names[#names + 1] = entry.name or entry.label or entry.text
    if type(entry.items) == "table" then collect(entry.items) end
  end
end
collect(require("filetree.integrations.menu").items())
local shown = table.concat(names, "\n")
t.eq(
  "the menu offers to check it out",
  shown:find("Check the folder out again", 1, true) ~= nil,
  true
)
t.eq("... and nothing for a file", {
  shown:find("Copy", 1, true),
  shown:find("Rename", 1, true),
  shown:find("Trash", 1, true),
  shown:find("Grep", 1, true),
  shown:find("Find", 1, true),
}, {})

-- ── and on what is there, as ever ─────────────────────────────────────────────

local _, said_there = quiet("top", function()
  staged.stage_copy()
end)
t.eq("the file beside it is not refused", said_there, 0)
staged.clear()

require("filetree.native").reset()
vim.cmd.cd("/")
t.finish("native_sparse_actions_spec")
