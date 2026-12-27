-- TESTS/native_sparse_tree_spec.lua -- the own tree shows what a sparse checkout leaves out, dimmed and without
-- a path; and without a sparse checkout no git is started for it. Real git on throwaway repositories.
--
--   nvim --clean --headless -u NONE -l TESTS/native_sparse_tree_spec.lua

-- argv as the plugin names it, not the full path it starts: that is planted_program_spec.lua's business
package.loaded["filetree.util.start_argv"] = nil
package.preload["filetree.util.start_argv"] = function()
  return function(argv)
    return argv
  end
end

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local t = dofile(here .. "/fake_tree.lua")
local r = dofile(here .. "/sparse_repo.lua")(t)
local sparse = require("filetree.native.sparse")
local git = require("filetree.native.sparse.git")
local native = require("filetree.native")

---Every program the plugin starts, whoever starts it: the repositories are made before it counts.
local started = {}
local real_system = vim.system
local function counting(on)
  started = {}
  vim.system = on
      and function(argv, ...)
        started[#started + 1] = table.concat(argv, " ")
        return real_system(argv, ...)
      end
    or real_system
end
local function settle(ms)
  vim.wait(ms or 150)
end

-- ── without a sparse checkout ─────────────────────────────────────────────────

local FILES = {
  ["keep/x"] = "X\n",
  ["part/on/disk"] = "D\n",
  ["part/off/one"] = "1\n",
  ["part/off/deep/two"] = "2\n",
  ["gone/three"] = "3\n",
  ["top"] = "T\n",
}
r.repo("plain", FILES)
r.repo("was", FILES)
r.git("was", "sparse-checkout", "set", "--cone", "keep")
r.git("was", "sparse-checkout", "disable")
vim.fn.mkdir(t.path("none/dir"), "p")

for _, case in ipairs({ "plain", "none", "was" }) do
  r.setup()
  counting(true)
  local view = r.tree(case)
  view:refresh()
  settle()
  t.eq(case .. ": no program is started", started, {})
  if case ~= "none" then
    t.eq("... the tree is what is on disk", r.rows(view), { "gone/", "keep/", "part/", "top" })
  end
  t.eq("... its keys are the ones they were", view.actions:get("sparse_checkout"), nil)
  counting(false)
  native.reset()
end

-- ── what is hidden, in its place ──────────────────────────────────────────────

r.repo("cone", FILES)
r.git("cone", "sparse-checkout", "set", "--cone", "keep", "part/on")
r.setup()
counting(true)
local view = r.tree("cone", "~gone/")
t.eq("the hidden folder stands where it would", r.rows(view), { "~gone/", "keep/", "part/", "top" })
t.eq("... one git for the whole tree", #started, 1)
view:expand(t.path("cone/part"))
t.eq("a folder that is there in part is not merged with what it has", r.rows(view), {
  "~gone/",
  "keep/",
  "part/",
  "  ~off/",
  "  on/",
  "top",
})
r.at(view, "~off/")
r.press("l")
r.at(view, "~deep/")
r.press("l")
t.eq("hidden folders open", r.rows(view), {
  "~gone/",
  "keep/",
  "part/",
  "  ~off/",
  "    ~deep/",
  "      ~two",
  "    ~one",
  "  on/",
  "top",
})
t.eq("... without another git", #started, 1)
view:refresh()
settle()
t.eq("a refresh asks nobody while git wrote nothing", #started, 1)
counting(false)

local row = r.at(view, "~two")
t.eq("a hidden entry has no path", row.node.path, nil)
local lnum = r.line(view, "~two")
local text = vim.api.nvim_buf_get_lines(view.buf, lnum - 1, lnum, false)[1]
t.eq("... and an icon of its own", vim.trim(text), "◌ two")
t.eq(
  "... the folder ends in a slash",
  vim.api.nvim_buf_get_lines(view.buf, r.line(view, "~gone/") - 1, -1, false)[1]:match("%S+$"),
  "gone/"
)
local render = require("filetree.native.render.line")
t.eq("... it is drawn dimmed", vim.api.nvim_get_hl(0, { name = "FiletreeHidden" }).link, "NonText")
t.eq("render keeps the name", render.render(row, {}).text:match("%S+$"), "two")

local adapter = require("filetree").adapter()
t.eq("the features see no node there", adapter.get_current_node(), nil)
t.eq("... the adapter says why", adapter.hidden_at_cursor(), "two")
t.eq("... nor among the visible ones", #vim.tbl_filter(function(node)
  return not vim.uv.fs_lstat(node.path)
end, adapter.get_visible_nodes()), 0)
t.eq("... nor by its path", adapter.get_node_line(t.path("cone/gone")), nil)
r.at(view, "top")
t.eq("on a real one nothing is hidden", adapter.hidden_at_cursor(), nil)

-- another order of the listing keeps them open
view:set_sort("name", true)
t.eq("descending: still open", r.line(view, "~two") ~= nil, true)
view:set_sort("name", false)

-- "open every folder" leaves them alone, except when asked for on one
view:collapse_all()
view:expand_all()
t.eq(
  "expand all: only what is there",
  { r.line(view, "~three"), r.line(view, "disk") ~= nil },
  { nil, true }
)
r.at(view, "~gone/")
r.press("E")
t.eq("... on a hidden folder: that one", r.line(view, "~three") ~= nil, true)

-- a file somebody put there is a file
r.write("cone/gone/mine", "MINE")
view:refresh()
t.eq(
  "a folder on disk is a folder",
  { r.line(view, "gone/") ~= nil, r.line(view, "~gone/") },
  { true, nil }
)
view:expand(t.path("cone/gone"))
t.eq(
  "... with what is hidden in it",
  { r.line(view, "~three") ~= nil, r.line(view, "mine") ~= nil },
  { true, true }
)
vim.fn.delete(t.path("cone/gone"), "rf")

-- the rules change outside
r.git("cone", "sparse-checkout", "set", "--cone", "gone")
view:refresh()
r.wait(function()
  return r.line(view, "~keep/") ~= nil
end)
t.eq("other rules: another tree", r.rows(view), { "gone/", "  three", "~keep/", "~part/", "top" })
r.git("cone", "sparse-checkout", "disable")
view:refresh()
settle()
t.eq(
  "switched off: nothing is hidden",
  r.rows(view),
  { "gone/", "  three", "keep/", "part/", "top" }
)
native.reset()

-- ── switched off ──────────────────────────────────────────────────────────────

r.git("cone", "sparse-checkout", "set", "--cone", "keep")
r.setup({ sparse_checkout = { enabled = false } })
counting(true)
view = r.tree("cone")
settle()
t.eq(
  "enabled = false: only what is there, no git",
  { r.rows(view), started },
  { { "keep/", "top" }, {} }
)
counting(false)
native.reset()

-- ── names ─────────────────────────────────────────────────────────────────────

if vim.fn.has("win32") == 0 then
  local NAMES = { "-dash", "a b", "back\\slash", "br[a]c", "new\nline", "st*r", "über" }
  local files = { ["keep/x"] = "X" }
  for _, name in ipairs(NAMES) do
    files[name .. "/" .. name] = name
  end
  r.repo("names", files)
  r.git("names", "sparse-checkout", "set", "--cone", "keep")
  r.setup()
  view = r.tree("names", "~st*r/")
  local shown = {}
  for _, line in ipairs(r.rows(view)) do
    shown[#shown + 1] = line:match("^~(.*)/$")
  end
  table.sort(shown)
  t.eq("every name as it is", shown, NAMES)
  native.reset()
end

-- ── a worktree and a submodule are their own ──────────────────────────────────

r.repo("main", FILES)
r.git("main", "worktree", "add", "-q", t.path("linked"), "-b", "linked")
r.git("linked", "sparse-checkout", "set", "--cone", "keep")
r.setup()
view = r.tree("linked", "~gone/")
t.eq("a linked worktree with one", r.rows(view), { "~gone/", "keep/", "~part/", "top" })
view = r.tree("main")
settle()
t.eq("... the main one has none", r.rows(view), { "gone/", "keep/", "part/", "top" })

r.repo("sub", FILES)
r.repo("super", { ["a"] = "A", ["big/b"] = "B" })
r.git("super", "-c", "protocol.file.allow=always", "submodule", "add", "-q", t.path("sub"), "mod")
r.git("super", "commit", "-q", "-m", "submodule")
r.git("super/mod", "sparse-checkout", "set", "--cone", "part/on")
view = r.tree("super")
view:expand(t.path("super/mod"))
r.wait(function()
  return r.line(view, "~gone/") ~= nil
end)
t.eq("a submodule with one, in a repository without", r.rows(view), {
  "big/",
  "mod/",
  "  ~gone/",
  "  ~keep/",
  "  part/",
  "  top",
  ".gitmodules",
  "a",
})

-- a sparse index holds a folder as one entry
r.git("linked", "sparse-checkout", "set", "--cone", "--sparse-index", "keep")
sparse.reset()
view = r.tree("linked", "~part/")
r.at(view, "~part/")
r.press("l")
t.eq("a sparse index: the folder has its content", r.line(view, "~off/") ~= nil, true)

-- ── an answer that comes too late ─────────────────────────────────────────────

native.reset()
r.setup()
local held = {}
local real_run = git.run
git.run = function(top, args, opts, cb)
  return real_run(top, args, opts, function(res)
    held[#held + 1] = function()
      cb(res)
    end
  end)
end
view = r.tree("linked")
r.wait(function()
  return #held == 1
end)
-- git wrote the rules anew after this answer was given
r.git("linked", "sparse-checkout", "set", "--cone", "gone")
table.remove(held, 1)()
settle()
t.eq("an answer from before the change is not shown", r.line(view, "~part/"), nil)
r.wait(function()
  return #held == 1
end)
table.remove(held, 1)()
view:refresh()
settle()
t.eq("... the next one is", r.rows(view), { "gone/", "~keep/", "~part/", "top" })
git.run = real_run

native.reset()
vim.cmd.cd("/")
t.finish("native_sparse_tree_spec")
