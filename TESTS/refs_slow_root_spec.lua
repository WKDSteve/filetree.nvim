-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/refs_slow_root_spec.lua -- what deletes, or offers to delete, waits for the project root of a
-- slow folder: the reference search of `d`, the classification of linked assets, the list of those assets
-- behind "Inspect first" and the list of unused files. Under the stand-in root of such a folder they would miss the links from the rest of the
-- project. The slowness is a gate in front of `util.dir_reader`; no network. No trash program runs:
-- guard and platform are stand-ins that move into a folder `bin` of the scratch folder.
--
--   nvim --clean --headless -u NONE -l TESTS/refs_slow_root_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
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

vim.fn.mkdir(t.path("bin"), "p")
local binned = 0
local function into_bin(path)
  binned = binned + 1
  local ok = uv.fs_rename(path, t.path(("bin/%d-%s"):format(binned, vim.fs.basename(path))))
  return { ok = ok == true }
end
package.loaded["filetree.features.fileops.trash.platform"] = {
  available = function()
    return true
  end,
  send = function(path, cb)
    cb(into_bin(path))
  end,
}
package.loaded["filetree.features.fileops.trash.guard"] = {
  send = function(paths, cb)
    cb(vim.tbl_map(into_bin, paths))
  end,
}
local asked = {} ---@type string[]
local yes = false -- the answer to a yes/no
package.loaded["filetree.util.confirm"] = function(opts)
  asked[#asked + 1] = opts.question
  opts.on_choice(yes)
end
local pick ---@type string?  the button of a chooser; its first one without
package.loaded["filetree.util.confirm_choice"] = function(title, options, cb)
  asked[#asked + 1] = title
  cb(vim.tbl_contains(options, pick) and pick or options[1])
end
local lists = {} ---@type table[]  the asset lists that were opened; none of them is confirmed
package.loaded["filetree.features.fileops.trash.asset_picker"] = {
  open = function(opts)
    local assets = require("filetree.refs").assets
    lists[#lists + 1] = { assets.basenames(opts.assets), assets.basenames(opts.kept) }
  end,
}
local listed ---@type string[]?
package.loaded["filetree.util.refs_picker"] = {
  pick = function(entries)
    listed = vim.tbl_map(function(entry)
      return vim.fs.basename(entry.file)
    end, entries)
  end,
}

local refs = require("filetree.refs")
local report = require("filetree.refs.report")
local trash = require("filetree.features.fileops.trash")

---@param extra? table
local function setup_refs(extra)
  refs.setup(vim.tbl_deep_extend("force", { providers = { markdown = true } }, extra or {}))
end
setup_refs()
trash.setup({ enabled = true, use_safety = false, confirm = true }, t.adapter)

---A project `name` that only a glob marker tells.
---@param name string
---@param files table<string, string[]>
local function project(name, files)
  t.put(name .. "/p-1.0-1.rockspec", { "" })
  for rel, lines in pairs(files) do
    t.put(name .. "/" .. rel, lines)
  end
end

local function there(rel)
  return uv.fs_lstat(t.path(rel)) ~= nil
end

-- ── `d` ───────────────────────────────────────────────────────────────────────
local DOC = { ["index.md"] = { "[x](docs/x.md)" }, ["docs/x.md"] = { "" } }

project("d", DOC)
slow()
t.at("d/docs/x.md")
trash.delete_current()
vim.wait(100)
t.eq("`d`: nothing is asked while the project is unknown", asked, {})
t.eq("... and it says why", t.heard("answers slowly"), true)
answer()
soon(function()
  return t.cat("d/index.md") == "[x](REF!)"
end)
t.eq(
  "... then the link above the folder is found",
  (asked[1] or ""):match("%d ref%(s%)"),
  "1 ref(s)"
)
t.eq("... and marked", { t.cat("d/index.md"), there("d/docs/x.md") }, { "[x](REF!)", false })

project_root.SETTLE_LIMIT_MS = 100
project("dead", DOC)
asked = {}
slow()
t.at("dead/docs/x.md")
trash.delete_current()
soon(function()
  return t.heard("Nothing was deleted")
end)
t.eq("`d`, a folder that never answers: said", t.heard("Nothing was deleted"), true)
answer()
vim.wait(100)
t.eq("... nothing is asked, not even late", asked, {})
t.eq("... and the file is there", there("dead/docs/x.md"), true)
project_root.SETTLE_LIMIT_MS = 30000

setup_refs({ on_delete = "off" })
project("off", DOC)
asked = {}
slow()
t.at("off/docs/x.md")
trash.delete_current()
t.eq("`d` without a reference search does not wait", #asked, 1)
answer()
setup_refs()

-- ── linked assets ─────────────────────────────────────────────────────────────
local ASSET = {
  ["index.md"] = { "![s](docs/assets/shot.png)" },
  ["docs/doc.md"] = { "![s](assets/shot.png)" },
  ["docs/assets/shot.png"] = { "PNG" },
}
setup_refs({ outgoing_assets = { enabled = true, on_delete = "auto" } })

---@param name string
---@return fun(): FiletreeAssetCandidate[]?
local function classify(name)
  local found
  refs.outgoing_assets(t.path(name .. "/docs/doc.md"), nil, function(candidates)
    found = candidates
  end)
  return function()
    return found
  end
end

project("c", ASSET)
slow()
local found = classify("c")
vim.wait(100)
t.eq("assets: not judged while the project is unknown", found(), nil)
answer()
soon(function()
  return found() ~= nil
end)
local deletable, kept = refs.assets.split(found() or {})
t.eq(
  "... then the one linked from above the folder is kept",
  { refs.assets.basenames(deletable), refs.assets.basenames(kept) },
  { {}, { "shot.png" } }
)

project_root.SETTLE_LIMIT_MS = 100
project("cdead", ASSET)
slow()
found = classify("cdead")
soon(function()
  return found() ~= nil
end)
t.eq("assets, a folder that never answers: none is offered", found(), {})
t.eq("... and it is said", t.heard("were not checked"), true)
answer()
project_root.SETTLE_LIMIT_MS = 30000
setup_refs()

-- ── the list of the assets ────────────────────────────────────────────────────
-- Searched under the folder of the document, `shared.png` would pass as an orphan.
local LIST = {
  ["index.md"] = { "![s](docs/assets/shared.png)" },
  ["docs/doc.md"] = { "![o](assets/own.png)", "![s](assets/shared.png)" },
  ["docs/assets/own.png"] = { "PNG" },
  ["docs/assets/shared.png"] = { "PNG" },
}
local function left(name)
  return {
    there(name .. "/docs/doc.md"),
    there(name .. "/docs/assets/own.png"),
    there(name .. "/docs/assets/shared.png"),
  }
end

---`d` on the document of a slow project `name`, with "Inspect first" as the answer to a chooser.
---@param name string
local function inspect(name)
  project(name, LIST)
  asked, lists, pick = {}, {}, "Inspect first"
  slow()
  t.at(name .. "/docs/doc.md")
  trash.delete_current()
end

setup_refs({ outgoing_assets = { enabled = true, on_delete = "ask" } })
inspect("l")
vim.wait(100)
t.eq("list: not offered while the project is unknown", { asked, lists }, { {}, {} })
answer()
soon(function()
  return #lists > 0
end)
t.eq(
  "... then with what is linked from above the folder kept",
  lists,
  { { { "own.png" }, { "shared.png" } } }
)
t.eq("... and nothing is deleted by opening it", left("l"), { true, true, true })

project_root.SETTLE_LIMIT_MS = 100
inspect("ldead")
soon(function()
  return t.heard("Nothing was deleted")
end)
t.eq("list, a folder that never answers: said", t.heard("Nothing was deleted"), true)
answer()
vim.wait(100)
t.eq("... no question and no list, not even late", { asked, lists }, { {}, {} })
t.eq("... and nothing is deleted", left("ldead"), { true, true, true })

-- without a reference search the document can still go, on a yes of its own: no asset goes with it
setup_refs({ on_delete = "off", outgoing_assets = { enabled = true, on_delete = "ask" } })
yes = true
inspect("loff")
soon(function()
  return #asked > 0
end)
t.eq("list, no reference search: the assets are not checked", t.heard("were not checked"), true)
t.eq("... a plain yes/no, no list", { asked, lists }, { { "Send to trash?" }, {} })
answer()
vim.wait(100)
t.eq("... and no asset is deleted", left("loff"), { false, true, true })
yes, pick = false, nil
project_root.SETTLE_LIMIT_MS = 30000
setup_refs()

-- ── unused files of a folder ──────────────────────────────────────────────────
local UNUSED = {
  ["index.md"] = { "![u](docs/assets/used.png)" },
  ["docs/assets/used.png"] = { "PNG" },
  ["docs/assets/orphan.png"] = { "PNG" },
}

project("u", UNUSED)
slow()
listed = nil
report.unused(t.path("u/docs/assets"))
vim.wait(100)
t.eq("unused: no list while the project is unknown", listed, nil)
answer()
soon(function()
  return listed ~= nil
end)
t.eq("... then without the file linked from above", listed, { "orphan.png" })

project_root.SETTLE_LIMIT_MS = 100
project("u-dead", UNUSED)
slow()
listed = nil
report.unused(t.path("u-dead/docs/assets"))
soon(function()
  return t.heard("nothing is offered")
end)
t.eq("unused, a folder that never answers: said", t.heard("nothing is offered"), true)
answer()
vim.wait(300)
t.eq("... and no list", listed, nil)
project_root.SETTLE_LIMIT_MS = 30000

-- ── unused files of the asset roots ───────────────────────────────────────────
project("a", {
  ["index.md"] = { "![u](assets/used.png)" },
  ["assets/used.png"] = { "PNG" },
  ["assets/orphan.png"] = { "PNG" },
  ["docs/sub/note.md"] = { "" },
})
local before = vim.fn.getcwd()
vim.cmd.cd(vim.fn.fnameescape(t.path("a/docs/sub")))
slow()
listed = nil
report.unused()
vim.wait(100)
t.eq("asset roots: no verdict while the project is unknown", t.heard("No directory"), false)
answer()
soon(function()
  return listed ~= nil
end)
t.eq("... then the folder of the project is checked", listed, { "orphan.png" })

project_root.SETTLE_LIMIT_MS = 100
slow()
listed = nil
report.unused()
soon(function()
  return t.heard("nothing is offered")
end)
t.eq(
  "asset roots, a folder that never answers: said, no list",
  { t.heard("nothing is offered"), t.heard("No directory"), listed },
  { true, false }
)
answer()
project_root.SETTLE_LIMIT_MS = 30000
-- the cwd's own listing is waited for as well: only what was asked for is answered, the rest stays slow
slow()
listed = nil
report.unused()
soon(function()
  local asked_for = held or {}
  held = {}
  for _, go in ipairs(asked_for) do
    go()
  end
  return listed ~= nil or t.heard("No directory")
end)
t.eq(
  "asset roots, the cwd itself is slow: waited for, not guessed",
  { listed, t.heard("No directory") },
  { { "orphan.png" }, false }
)
answer()

-- the cwd is the project root itself: its own marker counts, not the one of a project around it
project("outer", {})
project("outer/inner", {
  ["index.md"] = { "![u](assets/used.png)" },
  ["assets/used.png"] = { "PNG" },
  ["assets/orphan.png"] = { "PNG" },
})
vim.cmd.cd(vim.fn.fnameescape(t.path("outer/inner")))
project_root.clear_cache()
t.said = {}
listed = nil
report.unused()
soon(function()
  return listed ~= nil
end)
t.eq(
  "asset roots, cwd at the project root: the assets of this project are checked",
  { listed, t.heard("No directory") },
  { { "orphan.png" }, false }
)
-- the files are judged under the root the asset roots were taken from: a marker between the two
-- does not narrow the search, or what links from above it would be offered
setup_refs({ outgoing_assets = { roots = { "docs/assets" } } })
project("nested", {
  ["index.md"] = { "![u](docs/assets/used.png)" },
  ["docs/package.json"] = { "{}" },
  ["docs/assets/used.png"] = { "PNG" },
  ["docs/assets/orphan.png"] = { "PNG" },
})
vim.cmd.cd(vim.fn.fnameescape(t.path("nested")))
project_root.clear_cache()
t.said = {}
listed = nil
report.unused()
soon(function()
  return listed ~= nil
end)
t.eq(
  "asset roots, a marker below the root: the whole project is searched",
  listed,
  { "orphan.png" }
)
setup_refs()
vim.cmd.cd(vim.fn.fnameescape(before))

dir_reader.scandir = real_scandir
t.finish("refs_slow_root_spec")
