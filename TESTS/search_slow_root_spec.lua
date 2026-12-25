-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/search_slow_root_spec.lua -- find files, find directory and grep without a node, and
-- `:Filetree references`, in a folder that is slow to list: they wait for the project root instead of
-- searching the stand-in folder, and say which folder they search when it stays unknown. In a folder
-- that answers in time nothing waits. The slowness is a gate in front of `util.dir_reader`; the search
-- backends and the selection prompt are stand-ins, no program runs.
--
--   nvim --clean --headless -u NONE -l TESTS/search_slow_root_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
local project_root = require("filetree.features.infra.project_root")
project_root.LISTING_BUDGET_MS = 10000 -- a folder that is not slow is none on a busy machine either

--- Listings with a callback (only project_root's) are held back while `held` is a list.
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
  t.said = {}
end

---The folders answer.
local function answer()
  local waiting = held or {}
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

-- ── stand-ins ─────────────────────────────────────────────────────────────────

local searched = {} ---@type string[]
local function record(dir)
  searched[#searched + 1] = (dir:gsub("\\", "/"):gsub("/+$", ""))
  return true
end
package.loaded["filetree.util.pickers"] = {
  files = record,
  grep = record,
}
package.loaded["telescope.builtin"] = {
  find_files = function(opts)
    record(opts.cwd)
  end,
  live_grep = function(opts)
    record(opts.cwd)
  end,
  grep_string = function(opts)
    record(opts.cwd)
  end,
}
local listed ---@type string[]?
package.loaded["filetree.util.select"] = function(items)
  listed = items
end

require("filetree.refs").setup({ providers = { markdown = true } })
local find = require("filetree.features.search.find_files")
local grep = require("filetree.features.search.grep_in_dir")
local report = require("filetree.refs.report")
find.setup({ enabled = true }, t.adapter)
grep.setup({ enabled = true }, t.adapter)

t.put("proj/p-1.0-1.rockspec", { "" }) -- a glob marker: only the listing of the folder shows it
t.put("proj/readme.md", { "![p](sub/pkg/pic.png)" })
t.put("proj/sub/pkg/pic.png", { "PNG" })
t.put("proj/sub/pkg/deeper/x.txt", { "x" })
vim.cmd.cd(vim.fn.fnameescape(t.path("proj/sub/pkg")))
local ROOT = (t.path("proj"):gsub("\\", "/"))

local ENTRIES = {
  { "find", find.find },
  { "find_pickers", find.find_pickers },
  { "find_telescope", find.find_telescope },
  { "grep", grep.grep },
  { "grep_cword", grep.grep_cword },
  { "grep_pickers", grep.grep_pickers },
  { "grep_telescope", grep.grep_telescope },
}

-- ── a folder that answers ─────────────────────────────────────────────────────
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "needle" }) -- the word `grep_cword` reads
for _, entry in ipairs(ENTRIES) do
  project_root.clear_cache()
  searched, t.said = {}, {}
  entry[2]()
  t.eq(entry[1] .. ", fast: at once, the whole project", searched, { ROOT })
end

-- ── a slow folder ─────────────────────────────────────────────────────────────
for _, entry in ipairs(ENTRIES) do
  searched = {}
  slow()
  entry[2]()
  t.eq(entry[1] .. ", slow: nothing searched yet", searched, {})
  t.eq("... and it says why", t.heard("answers slowly"), true)
  answer()
  soon(function()
    return #searched > 0
  end)
  t.eq("... then the whole project", searched, { ROOT })
end

listed = nil
slow()
find.find_dirs()
t.eq("find_dirs, slow: nothing listed yet", listed, nil)
answer()
soon(function()
  return listed ~= nil
end)
t.eq("... then the directories of the project", listed, { "sub", "sub/pkg", "sub/pkg/deeper" })

-- only the newest of two waiting searches starts
searched = {}
slow()
grep.grep()
find.find()
answer()
soon(function()
  return #searched > 0
end)
vim.wait(100)
t.eq("asked twice while waiting: searched once", searched, { ROOT })

-- a named folder or a node is not waited for
searched = {}
slow()
grep.grep(t.path("proj/sub"))
t.at("proj/sub/pkg/deeper")
find.find()
t.node = nil
t.eq("a given folder and a node: at once", searched, { ROOT .. "/sub", ROOT .. "/sub/pkg/deeper" })
answer()

-- it never answers: searched after all, and said which folder
searched = {}
slow()
local limit = project_root.SETTLE_LIMIT_MS
project_root.SETTLE_LIMIT_MS = 100
find.find()
soon(function()
  return #searched > 0
end)
project_root.SETTLE_LIMIT_MS = limit
t.eq("unknown root: the stand-in is searched", searched, { ROOT .. "/sub/pkg" })
t.eq("... and it is named", t.heard("searching only"), true)
answer()

-- ── :Filetree references ──────────────────────────────────────────────────────
local count ---@type integer?
report.present = function(_, u)
  count = u.count
end
slow()
report.references(t.path("proj/sub/pkg/pic.png"))
vim.wait(100)
t.eq(
  "references, slow: nothing is reported yet",
  { count, t.heard("0 references") },
  { nil, false }
)
answer()
soon(function()
  return count ~= nil or t.heard("0 references")
end)
t.eq("... then the link from the project counts", count, 1)

t.finish("search_slow_root_spec")
