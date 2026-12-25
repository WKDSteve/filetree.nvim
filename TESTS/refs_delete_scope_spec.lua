-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/refs_delete_scope_spec.lua -- what offers a file for deletion searches the widest project around
-- it (the topmost marked folder or git repository below the home folder), so a use from outside its own
-- package counts: `refs unused` for a folder, a tree node and without an argument, the check before the
-- trash, and the assets of a deleted document. A listing of references keeps the nearest project. The trash
-- and the home folder are stand-ins; nothing leaves the scratch folder.
--
--   nvim --clean --headless -u NONE -l TESTS/refs_delete_scope_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

-- ── stand-ins ─────────────────────────────────────────────────────────────────

local scan = require("filetree.refs.scan")
local unreadable ---@type string?  basename `lines_of` cannot read
local real_lines = scan.lines_of
scan.lines_of = function(file)
  if vim.fs.basename(file) == unreadable then return nil end
  return real_lines(file)
end

local sent = {} ---@type string[]
package.loaded["filetree.features.fileops.trash.platform"] = {
  available = function()
    return true
  end,
  send = function(path, cb)
    sent[#sent + 1] = vim.fs.basename(path)
    cb({ ok = true })
  end,
  send_batch = function(paths, cb)
    cb(vim.tbl_map(function(path)
      sent[#sent + 1] = vim.fs.basename(path)
      return { ok = true }
    end, paths))
  end,
}
local listed ---@type table[]?
local choose ---@type fun(entries: table[])?
package.loaded["filetree.util.refs_picker"] = {
  pick = function(entries, _, on_confirm)
    listed, choose = entries, on_confirm
  end,
}

local refs = require("filetree.refs")
local assets = require("filetree.refs.assets")
local report = require("filetree.refs.report")
local trash = require("filetree.features.fileops.trash")
local project_root = require("filetree.features.infra.project_root")

local function setup_refs(extra)
  refs.setup(vim.tbl_deep_extend("force", { providers = { markdown = true } }, extra or {}))
end
setup_refs()
trash.setup({ enabled = true, use_safety = false, confirm = false }, t.adapter)
require("filetree").feature = function(name)
  return name == "trash" and trash or nil
end
require("filetree").adapter = function()
  return t.adapter
end

---@param cond fun(): boolean?
local function soon(cond)
  return (vim.wait(20000, cond, 5))
end

---`name` is a repository holding the package `name`/pkg with three pictures: one used from outside the
---package, one from inside it (relative to the package's root), one by nobody.
---@param name string
---@param marker string?  what makes `name` the outer project
local function project(name, marker)
  t.put(name .. "/" .. (marker or "package.json"), { "{}" })
  t.put(name .. "/docs/guide.md", { "![o](../pkg/assets/outer.png)" })
  t.put(name .. "/pkg/package.json", { "{}" })
  t.put(name .. "/pkg/page.md", { "![i](/assets/inner.png)" })
  for _, picture in ipairs({ "outer", "inner", "orphan" }) do
    t.put(name .. "/pkg/assets/" .. picture .. ".png", { "PNG" })
  end
  project_root.clear_cache()
  t.said, sent, listed, choose = {}, {}, nil, nil
end

---The names on the list once `start` has been answered.
---@param start fun()
---@return string[]?
local function list(start)
  listed = nil
  start()
  soon(function()
    return listed ~= nil or t.heard("nothing is offered") or t.heard("No directory")
  end)
  if not listed then return nil end
  local out = vim.tbl_map(function(entry)
    return vim.fs.basename(entry.file)
  end, listed)
  table.sort(out)
  return out
end

local ORPHAN = { "orphan.png" }

-- ── refs unused ───────────────────────────────────────────────────────────────
project("dir")
t.eq(
  "a folder: used from outside its package, or relative to it, is not offered",
  list(function()
    report.unused(t.path("dir/pkg/assets"))
  end),
  ORPHAN
)

project("git", ".git/HEAD")
t.eq(
  "a git repository is the outer project",
  list(function()
    report.unused(t.path("git/pkg/assets"))
  end),
  ORPHAN
)

project("node")
vim.bo.filetype = "fake-tree"
t.at("node/pkg/assets")
t.eq(
  "the tree node",
  list(function()
    report.unused()
  end),
  ORPHAN
)
vim.bo.filetype = ""

project("cwd")
local before = vim.fn.getcwd()
vim.cmd.cd(vim.fn.fnameescape(t.path("cwd/pkg")))
t.eq(
  "without an argument",
  list(function()
    report.unused()
  end),
  ORPHAN
)

-- `scan.root = "cwd"` is searched as configured
setup_refs({ scan = { root = "cwd" } })
t.eq(
  "scan.root = cwd: only the cwd is searched",
  list(function()
    report.unused()
  end),
  { "orphan.png", "outer.png" }
)
setup_refs()
vim.cmd.cd(vim.fn.fnameescape(before))

-- the check before the trash searches as widely as the list did
project("then")
list(function()
  report.unused(t.path("then/pkg/assets"))
end)
t.put("then/late.md", { "![l](pkg/assets/orphan.png)" })
t.said = {}
choose(listed)
soon(function()
  return #sent > 0 or t.heard("Not sent to the trash")
end)
t.eq("referenced from outside by now: not sent", sent, {})

-- what the wide search cannot read leaves nothing to offer, and it says where it looked
project("blind")
unreadable = "guide.md"
t.eq(
  "an unreadable file outside the package: nothing offered",
  list(function()
    report.unused(t.path("blind/pkg/assets"))
  end),
  nil
)
t.eq(
  "... with the file and the folder searched",
  { t.heard("guide.md"), t.heard("searched " .. t.path("blind") .. ")") },
  { true, true }
)
unreadable = nil

-- ── a listing keeps the nearest project ───────────────────────────────────────
project("listing")
report.references(t.path("listing/pkg/assets/outer.png"))
soon(function()
  return t.heard("references to")
end)
t.eq("references: the package alone", t.heard("0 references"), true)

-- ── the home folder is no project ─────────────────────────────────────────────
local real_home = vim.uv.os_homedir
vim.uv.os_homedir = function()
  return t.path("home")
end
t.put("home/package.json", { "{}" })
project("home/proj")
t.put("home/notes.md", { "![n](proj/pkg/assets/orphan.png)" })
t.eq(
  "a marker in the home folder does not widen the search",
  list(function()
    report.unused(t.path("home/proj/pkg/assets"))
  end),
  ORPHAN
)
vim.uv.os_homedir = real_home

-- ── the assets of a deleted document ──────────────────────────────────────────
project("cascade")
t.put("cascade/pkg/doc.md", { "![a](assets/outer.png)", "![b](assets/orphan.png)" })
local found
assets.classify(t.path("cascade/pkg/doc.md"), {}, function(candidates)
  found = candidates
end)
soon(function()
  return found ~= nil
end)
local offered, kept = assets.split(found)
t.eq(
  "cascade: the asset used from outside the package is kept",
  { assets.basenames(offered), assets.basenames(kept) },
  { { "orphan.png" }, { "outer.png" } }
)

t.finish("refs_delete_scope_spec")
