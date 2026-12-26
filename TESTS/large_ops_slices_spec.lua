-- TESTS/large_ops_slices_spec.lua -- work on many entries hands the editor back between them, and costs
-- what the entries cost, not their square. Counted are calls and pieces, no time is taken: the budget of
-- a piece is set to nothing, so every piece ends as soon as it may.
--
--   nvim --clean --headless -u NONE -l TESTS/large_ops_slices_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

local found, slices = pcall(require, "filetree.util.slices")
if found then slices.BUDGET_MS = 0 end

local refs = require("filetree.refs")
local scan = require("filetree.refs.scan")
refs.setup({ enabled = false })

local function wait_for(cond)
  return vim.wait(20000, cond, 1)
end

---Count the calls of `tbl[name]` while `fn` runs.
local function calls(tbl, name, fn)
  local real, n = tbl[name], 0
  tbl[name] = function(...)
    n = n + 1
    return real(...)
  end
  local ok, err = pcall(fn)
  tbl[name] = real
  assert(ok, err)
  return n
end

-- ── a paste of many entries ──────────────────────────────────────────────────

local copy_move = require("filetree.features.fileops.copy_move")
copy_move.setup({ enabled = true, use_safety = false, keymaps = {} }, t.adapter)

local function count(rel)
  return vim.fn.isdirectory(t.path(rel)) == 1 and #t.ls(rel) or 0
end

---Stage `files` under the fake tree and paste them into `to`.
local function paste(files, to)
  local marked = {}
  for i, rel in ipairs(files) do
    marked[i] = t.path(rel)
  end
  local features = require("filetree.features")
  local load = features.load
  features.load = function(name)
    if name == "marks" then
      return true,
        {
          count = function()
            return #marked
          end,
          get_marked = function()
            return marked
          end,
          clear_all = function() end,
        }
    end
    return load(name)
  end
  copy_move.stage("copy")
  features.load = load
  vim.fn.mkdir(t.path(to), "p")
  t.at(to)
  t.said = {}
  copy_move.paste()
end

local few, many = {}, {}
for i = 1, 60 do
  local rel = ("many/f%02d"):format(i)
  t.put(rel, { "x" })
  many[i] = rel
  if i <= 12 then few[i] = rel end
end

paste(few, "to_few")
t.eq("a paste of a few entries is over at once", count("to_few"), 12)

paste(many, "to_many")
t.eq("a paste of many entries is not over at once", count("to_many") < 60, true)
copy_move.paste()
t.eq("a second paste meanwhile is refused", t.heard("A paste is still running"), true)
t.eq(
  "... and the first one finishes",
  wait_for(function()
    return t.heard("Pasted 60/60")
  end),
  true
)
t.eq("... with every entry", count("to_many"), 60)

t.put("folder/dir/sub/a", { "a" })
for i = 1, 40 do
  t.put(("folder/dir/f%02d"):format(i), { "x" })
end
paste({ "folder/dir" }, "to_folder")
t.eq("the copy of a large folder is not over at once", count("to_folder/dir") < 41, true)
t.eq(
  "... and finishes",
  wait_for(function()
    return t.heard("Pasted 1/1")
  end),
  true
)
t.eq("... whole", { count("to_folder/dir"), t.cat("to_folder/dir/sub/a") }, { 41, "a" })

paste(many, "to_quit")
pcall(vim.api.nvim_exec_autocmds, "VimLeavePre", { group = "filetree_slices" })
t.eq("what is left is done before Neovim ends", count("to_quit"), 60)
-- the timer of the finished paste has nothing left to do
vim.wait(50)

-- ── a reference update over many files ───────────────────────────────────────

local apply = require("filetree.refs.apply")
local edits = {}
for i = 1, 30 do
  local rel = ("notes/n%02d.md"):format(i)
  t.put(rel, { "[t](old.md)" })
  edits[i] = {
    file = t.path(rel),
    line = 1,
    col = 5,
    text = "[t](old.md)",
    target = "old.md",
    new_target = "new.md",
    provider = "markdown",
  }
end

local done, seen_between = false, nil
vim.defer_fn(function()
  seen_between = not done
end, 0)
apply.run(edits, {}, function()
  done = true
end)
wait_for(function()
  return done and seen_between ~= nil
end)
t.eq("a timer is served in the middle of the update", seen_between, true)
t.eq("... which reaches every file", t.cat("notes/n30.md"), "[t](new.md)")

-- ── the searches of a cut of many files ──────────────────────────────────────

refs.setup({ enabled = true })
local moved = {}
for i = 1, 120 do
  moved[i] = t.path(("moved/m%03d.txt"):format(i))
  t.put(("moved/m%03d.txt"):format(i), { "" })
end
local run_plan = scan.run_plan
local open, started, most = {}, 0, 0
scan.run_plan = function(_, _, cb)
  started = started + 1
  open[#open + 1] = cb
  most = math.max(most, #open)
end
local answered
local handle = refs.prefetch(moved, { op = "move", root = t.work })
handle.await(function(result)
  answered = result
end)
t.eq("many searches are not all planned and started at once", started < 120, true)
local before_quit = started
pcall(vim.api.nvim_exec_autocmds, "VimLeavePre", { group = "filetree_slices" })
t.eq("at quit the rest is not planned or started: nobody needs it", started, before_quit)
wait_for(function()
  local cb = table.remove(open, 1)
  if cb then cb({}) end
  return answered ~= nil
end)
scan.run_plan = run_plan
t.eq("every search runs and the answer comes", { answered ~= nil, started >= 120 }, { true, true })
t.eq("... a few at a time", most <= 8, true)

-- ── resolving what a cut of many files found ─────────────────────────────────

local pathutil = require("filetree.refs.pathutil")
local result, moves = { refs = {}, plans = {} }, {}
for i = 1, 100 do
  local old = t.path(("cut/c%03d.md"):format(i))
  moves[old] = t.path(("dst/c%03d.md"):format(i))
  result.plans[old] = {
    markdown = {
      retarget = function()
        return "new.md"
      end,
    },
  }
  result.refs[i] =
    { file = old, line = 1, col = 1, target = "old.md", provider = "markdown", source = old }
end
local resolved
local keys = calls(pathutil, "key", function()
  resolved = refs.resolve(result, moves)
end)
t.eq("every reference is resolved", #resolved, 100)
t.eq(
  "a referring file that moved too is found at its new place",
  resolved[1].file:find("/dst/c") ~= nil,
  true
)
-- each against every moved path would be some twenty thousand
t.eq("... without comparing each with each moved path", keys < 1000, true)

-- ── an edit of a language server in many files ───────────────────────────────

local workspace_edit = require("filetree.util.workspace_edit")
local changes = {}
for i = 1, 40 do
  local rel = ("lsp/u%02d.txt"):format(i)
  t.put(rel, { "old" })
  changes[vim.uri_from_fname(t.path(rel))] = {
    {
      range = { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = 3 } },
      newText = "new",
    },
  }
end
local err, changed
local names = calls(vim.api, "nvim_buf_get_name", function()
  err, changed = workspace_edit.apply({ changes = changes }, "utf-16")
end)
t.eq("the edit is applied to every file", { err, #changed }, { nil, 40 })
-- each file against each of the buffers it made would be some two thousand
t.eq("... and the buffers are not read once per file and buffer", names < 800, true)

-- ── what the own tree reads again after a copy ──────────────────────────────

local changed_event = require("filetree.util.changed")
local view = require("filetree.native").ensure(t.work)
view:open("left")
local read = {}
view.refresh_path = function(_, p)
  read[#read + 1] = p
end
changed_event.emit("copy", t.path("many/f01"), t.path("to_few/f01"))
t.eq("after a copy only the target folder is read", read, { t.path("to_few/f01") })
read = {}
changed_event.emit("move", t.path("many/f01"), t.path("to_few/f01"))
t.eq("after a move both", #read, 2)
view.refresh_path = nil
view:close()

t.finish("large_ops_slices_spec")
