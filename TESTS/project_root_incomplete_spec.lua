-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/project_root_incomplete_spec.lua -- the root of a project in a slow folder is a stand-in until the folder
-- has been listed. What writes under a root (a saved session, links after a rename or a move, a template) waits for
-- the real one. The slowness is a gate in front of `util.dir_reader`; no network.
--
--   nvim --clean --headless -u NONE -l TESTS/project_root_incomplete_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
require("ui.kit").picker = nil -- the template list is the plain one
local uv = vim.uv
local project_root = require("filetree.features.infra.project_root")
project_root.LISTING_BUDGET_MS = 10000 -- a folder that is not slow is none on a busy machine either

-- Listings with a callback (only project_root's) are held back while `held` is a list.
local held
local dir_reader = require("filetree.util.dir_reader")
local real_scandir = dir_reader.scandir
dir_reader.scandir = function(dir, callback)
  if not held then return real_scandir(dir, callback) end
  table.insert(held, function()
    real_scandir(dir, callback)
  end)
  return true
end

---From here on every folder is slow, and none has been listed.
local function slow()
  project_root.clear_cache()
  project_root.LISTING_BUDGET_MS = 20
  held = {}
end

---The folders answer.
local function answer()
  local waiting = held
  held = nil
  project_root.LISTING_BUDGET_MS = 10000
  for _, go in ipairs(waiting) do
    go()
  end
end

---@param cond fun(): boolean?
local function soon(cond)
  return (vim.wait(10000, cond, 5))
end

---A project only a glob marker tells: `docs/x.md`, and a link to it in the folder above.
---@param name string
local function project(name)
  t.put(name .. "/p-1.0-1.rockspec", { "" })
  t.put(name .. "/index.md", { "[x](docs/x.md)" })
  t.put(name .. "/docs/x.md", { "" })
end

-- ── the answer says whether it is complete ────────────────────────────────────

project("find")
slow()
t.eq("a slow folder: a stand-in, and it says so", { project_root.find(t.path("find/docs/x.md")) }, {
  t.path("find/docs"),
  false,
})
local got
project_root.settle({ t.path("find/docs/x.md") }, function()
  got = { project_root.find(t.path("find/docs/x.md")) }
end)
t.eq("settle waits for the folder", got, nil)
answer()
soon(function()
  return got ~= nil
end)
t.eq("... and then the root is known", got, { t.path("find"), true })

for _, cache in ipairs({ true, false }) do
  project_root.setup({ enabled = true, cache = cache }, {})
  slow()
  got = nil
  project_root.settle({ t.path("find/docs/x.md"), t.path("find") }, function()
    held, project_root.LISTING_BUDGET_MS = {}, 20 -- slow again: the callback has its answer all the same
    got = { project_root.find(t.path("find/docs/x.md")) }
  end)
  answer()
  soon(function()
    return got ~= nil
  end)
  answer()
  t.eq("settle, cache = " .. tostring(cache), got, { t.path("find"), true })
end
project_root.setup({ enabled = true, cache = true }, {})
project_root.clear_cache()
got = nil
project_root.settle({ t.path("find/docs/x.md") }, function()
  got = true
end)
t.eq("a folder that answers at once is not waited for", got, true)

-- a folder that never answers
project_root.SETTLE_LIMIT_MS = 100
slow()
got = nil
project_root.settle({ t.path("find/docs/x.md") }, function(known)
  got = known
end)
soon(function()
  return got ~= nil
end)
t.eq("a folder that never answers: given up after the limit", got, false)
got = nil
answer()
vim.wait(100)
t.eq("... and the late answer does not call back again", got, nil)
project_root.SETTLE_LIMIT_MS = 30000

-- no time to wait at all; in a Neovim of its own, one that goes round in circles never comes back
t.put("circle.lua", {
  ("vim.opt.rtp = %q"):format(vim.o.rtp),
  'local project_root = require("filetree.features.infra.project_root")',
  "project_root.LISTING_BUDGET_MS = 0",
  "local got",
  ("project_root.settle({ %q }, function(known) got = known end)"):format(t.path("find/docs/x.md")),
  "vim.wait(10000, function() return got ~= nil end, 5)",
  'vim.cmd(got and "qall!" or "cquit 3")',
})
local circle = vim
  .system({
    vim.v.progpath,
    "-n",
    "-i",
    "NONE",
    "--clean",
    "--headless",
    "-u",
    "NONE",
    "-S",
    t.path("circle.lua"),
  })
  :wait(20000)
t.eq("settle asks on instead of going round in circles", circle.code, 0)

-- ── session ───────────────────────────────────────────────────────────────────

local real_stdpath = vim.fn.stdpath
vim.fn.stdpath = function(what)
  return what == "data" and t.path("data") or real_stdpath(what)
end
local session = require("filetree.features.org.session")
local expanded, restored = {}, nil
local tree = {
  name = "stub",
  get_winid = function()
    return -1
  end,
  get_root_path = function()
    return nil
  end,
  get_expanded_paths = function()
    return expanded
  end,
  expand_paths = function(paths)
    restored = paths
  end,
}
---@return table<string, string[]>
local function stored()
  local data = vim.json.decode(t.cat("data/filetree/sessions.json"))
  return vim.tbl_map(function(entry)
    return entry.expanded
  end, data.sessions or data)
end
project("session")
vim.cmd.edit(vim.fn.fnameescape(t.path("session/docs/x.md")))
session.setup({ enabled = true, auto_save = false, auto_restore = false }, tree)
expanded = { "a", "b" }
session.save()
local good = stored()
t.eq("the state is saved under the project", vim.tbl_values(good), { { "a", "b" } })

-- a new editor in the slow folder: nothing is known of its project yet
package.loaded["filetree.features.org.session"] = nil
session = require("filetree.features.org.session")
slow()
session.setup({ enabled = true, auto_save = false, auto_restore = false }, tree)
session.restore()
expanded = {}
session.save()
t.eq("saved before the project is known: the store stays as it is", stored(), good)
vim.wait(150)
t.eq("restore waits as well", restored, nil)
answer()
soon(function()
  return restored ~= nil
end)
t.eq("... and follows once the project is known", restored, { "a", "b" })

-- the folder has answered, but the restore that waited for it has not run yet: quitting right then
package.loaded["filetree.features.org.session"] = nil
session = require("filetree.features.org.session")
slow()
session.setup({ enabled = true, auto_save = false, auto_restore = false }, tree)
restored = nil
session.restore()
answer()
expanded = {}
vim.wait(500, function() -- the listing arrives; `fast_only`: what is scheduled does not run
  return false
end, 5, true)
session.save()
t.eq("saved between answer and restore: the store stays as it is", stored(), good)
soon(function()
  return restored ~= nil
end)
vim.wait(150)

-- given up, and the folder answers after all: the tree still does not show what is stored
project_root.SETTLE_LIMIT_MS = 100
slow()
restored = nil
session.restore()
vim.wait(300)
answer()
session.save()
t.eq("given up on the restore: the store stays as it is", stored(), good)
t.eq("... and the tree as well", restored, nil)
session.restore()
soon(function()
  return restored ~= nil
end)
t.eq("... and asked again it is restored", restored, { "a", "b" })
project_root.SETTLE_LIMIT_MS = 30000
vim.wait(150)

-- by the time the folder answers somebody works on another project
t.put("other/q-1.0-1.rockspec", { "" })
t.put("other/z.md", { "" })
slow()
restored = nil
session.restore()
vim.cmd.edit(vim.fn.fnameescape(t.path("other/z.md")))
got = nil
project_root.settle({ t.path("session/docs/x.md") }, function() -- its turn is after the restore
  got = true
end)
answer()
soon(function()
  return got
end)
vim.wait(300) -- a restore opens the folders 100 ms later
t.eq("a late restore leaves the tree of another project alone", restored, nil)
vim.cmd.edit(vim.fn.fnameescape(t.path("session/docs/x.md")))
session.restore()
soon(function()
  return restored ~= nil
end)
vim.wait(150)

slow()
expanded = { "c" }
session.save()
t.eq("known once: saved under that project", vim.tbl_values(stored()), { { "c" } })
project("elsewhere")
t.put("elsewhere/docs/y.md", { "" })
vim.cmd.edit(vim.fn.fnameescape(t.path("elsewhere/docs/y.md")))
expanded = { "d" }
session.save()
t.eq("... but not the state of a file outside of it", vim.tbl_values(stored()), { { "c" } })

vim.cmd.edit(vim.fn.fnameescape(t.path("session/docs/x.md")))
session.clear()
t.eq("clear waits as well", vim.tbl_values(stored()), { { "c" } })
answer()
soon(function()
  return vim.deep_equal(vim.tbl_values(stored()), { { "d" } })
end)
t.eq(
  "... and clears the project; the state of the file outside is saved by now",
  vim.tbl_values(stored()),
  {
    { "d" },
  }
)
t.eq("... under its project, not the stand-in", vim.fs.basename((next(stored()))), "elsewhere")
vim.fn.stdpath = real_stdpath

-- leaving Neovim: one short wait at most, no further folder is asked for the save
project("leave")
t.put("leave.lua", {
  ("vim.opt.rtp = %q"):format(vim.o.rtp),
  "local asked = 0",
  'require("filetree.util.dir_reader").scandir = function()',
  "  asked = asked + 1",
  "  return true",
  "end",
  ("vim.fn.stdpath = function() return %q end"):format(t.path("leave-data")),
  'require("filetree.features.infra.project_root").LISTING_BUDGET_MS = 20',
  ("vim.cmd.edit(vim.fn.fnameescape(%q))"):format(t.path("leave/docs/x.md")),
  'local session = require("filetree.features.org.session")',
  'session.setup({ enabled = true, auto_save = true, auto_restore = false }, { name = "stub",',
  "  get_expanded_paths = function() return {} end })",
  'vim.api.nvim_create_autocmd("VimLeavePre", { callback = function()',
  ("  vim.fn.writefile({ tostring(asked) }, %q)"):format(t.path("asked")),
  "end })",
  "vim.cmd.qall()",
})
local left = vim
  .system({
    vim.v.progpath,
    "-n",
    "-i",
    "NONE",
    "--clean",
    "--headless",
    "-u",
    "NONE",
    "-S",
    t.path("leave.lua"),
  })
  :wait(60000)
t.eq("leaving asks one folder and no other", { left.code, t.cat("asked") }, { 0, "1" })

-- ── rename and move: links from the whole project ─────────────────────────────

local refs = require("filetree.refs")
refs.setup({ on_rename = "auto", on_move = "auto", providers = { markdown = true } })
local typed
require("ui.kit").input = function(opts)
  opts.on_submit(typed)
end

---@param name string
---@param act fun()
---@param want string  the link in index.md afterwards
local function follows(name, act, want)
  project(name)
  slow()
  t.at(name .. "/docs/x.md")
  act()
  vim.wait(100)
  t.eq(name .. ": nothing happens while the project is unknown", t.ls(name .. "/docs"), { "x.md" })
  answer()
  soon(function()
    return t.cat(name .. "/index.md") == want
  end)
  t.eq(name .. ": the link above the folder follows", t.cat(name .. "/index.md"), want)
end

local on = { enabled = true, use_safety = false, confirm = false, keymaps = {} }
local rename = require("filetree.features.fileops.smart_rename")
rename.setup(on, t.adapter)
follows("rename", function()
  typed = "y.md"
  rename.rename_current()
end, "[x](docs/y.md)")

local move = require("filetree.features.fileops.move")
move.setup(on, t.adapter)
vim.fn.mkdir(t.path("move/to"), "p")
follows("move", function()
  move.move(t.path("move/to"))
end, "[x](to/x.md)")

local copy_move = require("filetree.features.fileops.copy_move")
copy_move.setup(on, t.adapter)
vim.fn.mkdir(t.path("cut/to"), "p")
follows("cut", function()
  copy_move.stage("cut")
  t.at("cut/to")
  copy_move.paste()
end, "[x](to/x.md)")

local batch = require("filetree.features.fileops.rename_batch")
local real_nodes = t.adapter.get_visible_nodes
t.adapter.get_visible_nodes = function()
  return { { path = t.path("batch/docs/x.md"), type = "file" } }
end
batch.setup(on, t.adapter)
follows("batch", function()
  batch.open()
  local buf = vim.api.nvim_get_current_buf()
  for i, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    if line:find("x.md", 1, true) then
      vim.api.nvim_buf_set_lines(buf, i - 1, i, false, { (line:gsub("x%.md", "y.md")) })
    end
  end
  vim.cmd.write()
end, "[x](docs/y.md)")
t.adapter.get_visible_nodes = real_nodes

-- ── called off ───────────────────────────────────────────────────────────────

project("dead")
project_root.SETTLE_LIMIT_MS = 100
slow()
t.at("dead/docs/x.md")
typed = "y.md"
local ended
rename.rename_current(function(err)
  ended = err or "renamed"
end)
soon(function()
  return ended ~= nil
end)
t.eq("the folder never answers: nothing is renamed", t.ls("dead/docs"), { "x.md" })
t.eq("... who asked is told", ended and ended:find("does not answer", 1, true) ~= nil, true)
t.eq("... and so is the person", t.heard("does not answer"), true)
batch.setup(on, t.adapter)
local answered
require("filetree.refs.settled")
  .prefetch({ t.path("dead/docs/x.md") }, { op = "rename" })
  .await(function()
    answered = "found"
  end, function()
    answered = "cancelled"
  end)
soon(function()
  return answered ~= nil
end)
t.eq("cancelled instead of answered", answered, "cancelled")

-- a cut staged while the folder is dead, pasted when it is back
t.at("dead/docs/x.md")
copy_move.stage("cut")
vim.wait(300)
answer()
vim.fn.mkdir(t.path("dead/to"), "p")
t.at("dead/to")
copy_move.paste()
soon(function()
  return t.cat("dead/index.md") == "[x](to/x.md)"
end)
t.eq("asked again it goes through", t.cat("dead/index.md"), "[x](to/x.md)")
project_root.SETTLE_LIMIT_MS = 30000

project("gone")
slow()
t.at("gone/docs/x.md")
typed, ended = "y.md", nil
rename.rename_current(function(err)
  ended = err or "renamed"
end)
assert(uv.fs_rename(t.path("gone/docs/x.md"), t.path("gone/docs/moved.md")))
answer()
soon(function()
  return ended ~= nil
end)
t.eq(
  "renamed elsewhere meanwhile: called off",
  ended:find("gone in the meantime", 1, true) ~= nil,
  true
)
t.eq("... and nothing was touched", t.ls("gone/docs"), { "moved.md" })

-- pasted twice while the folder is slow
project("twice")
vim.fn.mkdir(t.path("twice/to"), "p")
slow()
t.at("twice/docs/x.md")
copy_move.stage("cut")
t.at("twice/to")
copy_move.paste()
copy_move.paste()
t.said = {}
answer()
soon(function()
  return t.heard("gone in the meantime")
end)
t.eq("pasted twice: moved once", { t.ls("twice/to"), t.ls("twice/docs") }, { { "x.md" }, {} })
t.eq("... and the second one is called off", t.heard("gone in the meantime"), true)
t.eq("... without an attempt that fails", t.heard("Failed"), false)

-- asked once more when the root is known, but the search still runs
do
  project("late")
  slow()
  local real_prefetch, searched, ran = refs.prefetch, {}, {}
  refs.prefetch = function()
    return {
      await = function(cb)
        searched[#searched + 1] = cb
      end,
    }
  end
  local file = t.path("late/docs/x.md")
  local handle = require("filetree.refs.settled").prefetch({ file }, { op = "move" })
  local function ask(name)
    handle.await(function()
      ran[#ran + 1] = name
      os.remove(file)
    end, function()
      ran[#ran + 1] = name .. " called off"
    end)
  end
  ask("first")
  answer()
  soon(function()
    return #searched == 1
  end)
  ask("second")
  for _, cb in ipairs(searched) do
    cb({})
  end
  refs.prefetch = real_prefetch
  t.eq("asked again during the search: runs once", ran, { "first", "second called off" })
end

-- ── the links in a moved file itself ──────────────────────────────────────────

local outgoing = require("filetree.refs.outgoing")
local real_scan, root_of = outgoing.scan, {}
outgoing.scan = function(path, opts, cb)
  root_of[#root_of + 1] = opts.root
  return real_scan(path, opts, cb)
end
for _, n in ipairs({ 1, 25 }) do -- in one go, and in portions
  local moves, name = {}, "own" .. n
  project(name)
  for i = 1, n do
    t.put(("%s/docs/m%d.md"):format(name, i), { "" })
    moves[t.path(("%s/m%d.md"):format(name, i))] = t.path(("%s/docs/m%d.md"):format(name, i))
  end
  slow()
  root_of, got = {}, nil
  require("filetree.refs.own_links").collect(moves, { op = "move", cfg = refs.config() }, function()
    got = true
  end)
  answer()
  soon(function()
    return got
  end)
  local want = {}
  for i = 1, n do
    want[i] = t.path(name)
  end
  t.eq(("own links of %d file(s): resolved in the project"):format(n), root_of, want)
end
outgoing.scan = real_scan

-- ── template ──────────────────────────────────────────────────────────────────

project("template")
t.put("templates/one.txt", { "${module}" })
local template = require("filetree.features.fileops.create_from_template")
template.setup(
  { enabled = true, template_dir = t.path("templates"), open_after = false },
  t.adapter
)
require("ui.kit").select = function(opts)
  for i, item in ipairs(opts.items) do
    if item.tmpl and item.tmpl.name == "one.txt" then opts.on_select(item, i) end
  end
end
typed = "new.txt"
slow()
template.open(t.path("template/docs"))
vim.wait(100)
answer()
soon(function()
  return uv.fs_stat(t.path("template/docs/new.txt")) ~= nil
end)
t.eq("a template: the module counts from the project", t.cat("template/docs/new.txt"), "docs.new")

typed = "late.txt"
slow()
template.open(t.path("template/docs"))
t.put("template/docs/late.txt", { "mine" })
answer()
soon(function()
  return t.heard("exists by now")
end)
t.eq("a file that came to lie there meanwhile is kept", t.cat("template/docs/late.txt"), "mine")

dir_reader.scandir = real_scandir
t.finish("project_root_incomplete_spec")
