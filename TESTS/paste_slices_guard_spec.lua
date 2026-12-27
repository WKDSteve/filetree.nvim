-- TESTS/paste_slices_guard_spec.lua -- a paste that goes on in pieces while the check for mounted volumes is still
-- running, for a cut onto another drive (copy, then delete): whatever breaks off, the source is whole. The other drive
-- and the check are stand-ins, nothing is mounted; the budget of a piece is nothing, so every piece ends early.
--
--   nvim --clean --headless -u NONE -l TESTS/paste_slices_guard_spec.lua

---@diagnostic disable: duplicate-set-field
local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

require("filetree.refs").setup({ enabled = false })
require("filetree.util.slices").BUDGET_MS = 0
local uv = vim.uv

-- "the other drive": a rename out of `<run>/src` fails like one across drives, `vim.fn.rename` then copies and deletes
local fsops = require("lib.nvim.cross.fs.mutate")
local rename_file = fsops.rename_file
fsops.rename_file = function(src, dst, opts)
  if src:find("/src/", 1, true) and not dst:find(".replaced-", 1, true) then
    return false, "EXDEV: cross-device link not permitted"
  end
  return rename_file(src, dst, opts)
end
local breaks = {} ---@type table<string, "copy"|"delete">  by file name: where the move across breaks off
vim.fn.rename = function(src, dst)
  local how = breaks[vim.fs.basename(src)]
  if how == "copy" then
    vim.fn.writefile({ "half" }, dst)
    return -1
  end
  assert(uv.fs_copyfile(src, dst))
  if how ~= "delete" then assert(uv.fs_unlink(src)) end
  return 0
end

-- the check: answers when the spec says so
local xdg = require("filetree.features.fileops.trash.xdg")
local pending, asked_waiting, asked_blocking = {}, 0, 0
local mounted = {} ---@type table<string, true>  by file name
xdg.mounted_async = function(path, done)
  asked_waiting = asked_waiting + 1
  pending[#pending + 1] = function()
    done(mounted[vim.fs.basename(path)] and "something is mounted below it" or nil)
  end
end
xdg.mounted = function()
  asked_blocking = asked_blocking + 1
end

local marked = {}
local features = require("filetree.features")
local load = features.load
features.load = function(name)
  if name ~= "marks" then return load(name) end
  return true,
    {
      count = function()
        return #marked
      end,
      get_marked = function()
        return marked
      end,
      clear_all = function()
        marked = {}
      end,
    }
end

local copy_move = require("filetree.features.fileops.copy_move")
copy_move.setup({ enabled = true, use_safety = false, keymaps = {} }, t.adapter)

local N = 30
local function name(i)
  return ("f%02d"):format(i)
end

---Cut `<run>/src/*` and paste it over the files of the same names in `<run>/dst`.
local function start(run)
  copy_move.clear()
  marked, pending, t.said, t.answer = {}, {}, {}, "Overwrite"
  asked_waiting, asked_blocking = 0, 0
  for i = 1, N do
    t.put(("%s/src/%s"):format(run, name(i)), { "new " .. i })
    t.put(("%s/dst/%s"):format(run, name(i)), { "old " .. i })
    marked[i] = t.path(("%s/src/%s"):format(run, name(i)))
  end
  copy_move.stage("cut")
  t.at(run .. "/dst")
  copy_move.paste()
end

---Answer the check once, after the timers that are due.
local function answer()
  local due = table.remove(pending, 1)
  if due then due() end
end

local function paste_over()
  return t.heard("Pasted ")
end

---`moved` | `untouched`, or what else: a file is never in neither place and never half of each.
local function state(run, i)
  local src, dst = t.cat(run .. "/src/" .. name(i)), t.cat(run .. "/dst/" .. name(i))
  if src == nil and dst == "new " .. i then return "moved" end
  if src == "new " .. i and dst == "old " .. i then return "untouched" end
  return ("src=%s dst=%s"):format(tostring(src), tostring(dst))
end

local function others(run, except)
  local bad = {}
  for i = 1, N do
    if not except[i] and state(run, i) ~= "moved" then bad[#bad + 1] = name(i) end
  end
  return bad
end

-- ── a paste in pieces, the check behind it ───────────────────────────────────

breaks = { [name(25)] = "copy", [name(26)] = "delete" }
mounted = { [name(27)] = true }
start("a")
t.eq("nothing is replaced before the check has answered", state("a", 1), "untouched")

local halves, refused_meanwhile, changed_target = {}, false, false
vim.wait(20000, function()
  -- at every stop of the paste, each file is on one side or the other
  for i = 1, N do
    local s = state("a", i)
    if i ~= 28 and s ~= "moved" and s ~= "untouched" then
      halves[#halves + 1] = name(i) .. " " .. s
    end
  end
  if not refused_meanwhile and state("a", 1) == "moved" then
    copy_move.paste()
    refused_meanwhile = t.heard("A paste is still running")
  end
  -- the check of the 28th is running: its target is written to meanwhile
  if not changed_target and state("a", 27) == "untouched" and t.heard("mounted below it") then
    if #pending == 1 then
      t.put("a/dst/" .. name(28), { "written meanwhile" })
      changed_target = true
    end
  end
  answer()
  return paste_over()
end, 1)

t.eq("a second paste is refused while the check runs", refused_meanwhile, true)
t.eq("every file is whole at every stop", halves, {})
t.eq("the check was asked again after the first piece, without holding the editor", {
  asked_waiting > N,
  asked_blocking,
}, { true, 0 })
t.eq("a copy that breaks off: source and old target stay", state("a", 25), "untouched")
t.eq("a source that cannot be removed: nothing is replaced", state("a", 26), "untouched")
t.eq("what the check refuses is left alone", state("a", 27), "untouched")
t.eq(
  "a target written to while its check ran is not overwritten",
  { changed_target, t.cat("a/src/" .. name(28)), t.cat("a/dst/" .. name(28)) },
  { true, "new 28", "written meanwhile" }
)
t.eq(
  "everything else is moved",
  others("a", { [25] = true, [26] = true, [27] = true, [28] = true }),
  {}
)
t.eq("nothing set aside is left over", #vim.fn.glob(t.path("a/dst/*.replaced-*"), true, true), 0)

-- ── Neovim ends while the paste waits for the check ──────────────────────────

breaks, mounted = { [name(29)] = "copy" }, {}
start("b")
vim.wait(20000, function()
  if state("b", 20) == "moved" and #pending > 0 then return true end
  answer()
  return false
end, 1)
t.eq(
  "it waits for the check of a later file",
  { paste_over(), state("b", 30) },
  { false, "untouched" }
)
local late = pending
pcall(vim.api.nvim_exec_autocmds, "VimLeavePre", { group = "filetree_slices" })
t.eq(
  "what is left is done before Neovim ends",
  { paste_over(), others("b", { [29] = true }) },
  { true, {} }
)
t.eq("... each target looked at before it is replaced", asked_blocking > 0, true)
t.eq("... and a copy that breaks off then still keeps the source", state("b", 29), "untouched")
for _, due in ipairs(late) do
  due()
end
vim.wait(50)
t.eq("an answer that comes afterwards changes nothing", state("b", 29), "untouched")

-- ── a real `:qa` while the first check is still running ──────────────────────

-- in an editor of its own: the check never answers, quitting ends it, and the paste has to end then and there
local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local data = t.path("quit")
t.put("quit/src/a-dir/inside", { "new" })
t.put("quit/dst/a-dir/inside", { "old" })
for i = 1, N do
  t.put(("quit/src/%s"):format(name(i)), { "new " .. i })
end
local script = table.concat({
  ("local t = dofile(%q)"):format(here .. "/fake_tree.lua"),
  ("local data, n = %q, %d"):format(data, N),
  [[require("filetree.refs").setup({ enabled = false })
require("filetree.util.slices").BUDGET_MS = 0
require("filetree.features.fileops.trash.xdg").MOUNTINFO = data .. "/no-such-list"
require("filetree.features.fileops.trash.device_walk").walk_async = function(_, _, _, done)
  return done -- never answers; ending the check calls it with the reason
end
local marked = { data .. "/src/a-dir" }
for i = 1, n do
  marked[#marked + 1] = data .. "/src/" .. ("f%02d"):format(i)
end
local features = require("filetree.features")
local load = features.load
features.load = function(name)
  if name ~= "marks" then return load(name) end
  return true, {
    count = function() return #marked end,
    get_marked = function() return marked end,
    clear_all = function() marked = {} end,
  }
end
local copy_move = require("filetree.features.fileops.copy_move")
copy_move.setup({ enabled = true, use_safety = false, keymaps = {} }, t.adapter)
copy_move.stage("cut")
t.answer = "Overwrite"
t.node = { path = data .. "/dst", name = "dst", type = "directory" }
copy_move.paste()
vim.wait(300)
vim.cmd("qa!")]],
}, "\n")
t.put("child.lua", vim.split(script, "\n"))
local child = vim
  .system({ vim.v.progpath, "--clean", "--headless", "-u", "NONE", "-l", t.path("child.lua") })
  :wait(60000)
local left = {}
for i = 1, N do
  if t.cat("quit/dst/" .. name(i)) ~= "new " .. i then left[#left + 1] = name(i) end
end
t.eq("quitting during the first check still finishes the paste", { child.code, left }, { 0, {} })
t.eq(
  "... and what was not checked is left as it was",
  { t.cat("quit/src/a-dir/inside"), t.cat("quit/dst/a-dir/inside") },
  { "new", "old" }
)

t.finish("paste_slices_guard_spec")
