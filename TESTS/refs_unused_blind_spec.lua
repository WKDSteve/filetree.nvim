-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/refs_unused_blind_spec.lua -- a referrer nobody can read and a provider that fails to plan leave the
-- result of a reference search incomplete: `refs unused` offers nothing, the check before the trash sends
-- nothing, the assets of a deleted document are kept, and each message names the file or the provider. "Cannot
-- be read" is a stand-in for `scan.lines_of`; the trash is a stand-in, nothing leaves the scratch folder.
--
--   nvim --clean --headless -u NONE -l TESTS/refs_unused_blind_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

local scan = require("filetree.refs.scan")
local markdown = require("filetree.refs.providers.markdown")

-- ── stand-ins ─────────────────────────────────────────────────────────────────

local unreadable ---@type string?  basename `lines_of` cannot read
local vanishes ---@type string?  basename that is deleted the moment it is read
local real_lines = scan.lines_of
scan.lines_of = function(file)
  local name = vim.fs.basename(file)
  if name == vanishes then vim.fn.delete(file) end
  if name == unreadable or name == vanishes then return nil end
  return real_lines(file)
end

local broken ---@type string?  basename the markdown provider fails to plan for
local real_plan = markdown.plan
markdown.plan = function(path, ctx)
  if vim.fs.basename(path) == broken then error("no plan") end
  return real_plan(path, ctx)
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
local listed ---@type table[]?  the entries of the list of unused files
local choose ---@type fun(entries: table[])?  confirms that list
package.loaded["filetree.util.refs_picker"] = {
  pick = function(entries, _, on_confirm)
    listed, choose = entries, on_confirm
  end,
}

local refs = require("filetree.refs")
local assets = require("filetree.refs.assets")
local report = require("filetree.refs.report")
local usage = require("filetree.refs.usage")
local trash = require("filetree.features.fileops.trash")

refs.setup({ providers = { markdown = true } })
trash.setup({ enabled = true, use_safety = false, confirm = false }, t.adapter)
require("filetree").feature = function(name)
  return name == "trash" and trash or nil
end

---@param cond fun(): boolean?
local function soon(cond)
  return (vim.wait(20000, cond, 5))
end

---A project with one used and one unused picture.
---@param name string
local function project(name)
  t.put(name .. "/.git/HEAD", { "ref: refs/heads/main" })
  t.put(name .. "/index.md", { "![u](assets/used.png)" })
  t.put(name .. "/assets/used.png", { "PNG" })
  t.put(name .. "/assets/orphan.png", { "PNG" })
  t.said, sent, listed, choose = {}, {}, nil, nil
end

---Sweep the assets of `name` and wait for the list or the refusal.
local function sweep(name)
  report.unused(t.path(name .. "/assets"))
  soon(function()
    return listed ~= nil or t.heard("nothing is offered")
  end)
end

local function names(entries)
  return vim.tbl_map(function(entry)
    return vim.fs.basename(entry.file)
  end, entries or {})
end

-- ── the list of unused files ──────────────────────────────────────────────────
project("ok")
sweep("ok")
t.eq("all readable: the unused file is listed", names(listed), { "orphan.png" })

project("locked")
unreadable = "index.md"
sweep("locked")
t.eq("unreadable referrer: no list", listed, nil)
t.eq(
  "... and the message names the file",
  { t.heard("could not be read"), t.heard("index.md") },
  { true, true }
)
unreadable = nil

project("gone")
t.put("gone/other.md", { "used.png orphan.png" })
vanishes = "other.md"
sweep("gone")
t.eq("a referrer gone meanwhile is no gap", names(listed), { "orphan.png" })
vanishes = nil

project("plan")
broken = "used.png"
sweep("plan")
t.eq("a provider that cannot plan: no list", listed, nil)
t.eq(
  "... and the message names the provider and the file",
  { t.heard("'markdown' for"), t.heard("used.png") },
  { true, true }
)
broken = nil

-- ── the check before the trash ────────────────────────────────────────────────
---List `name`, then `spoil`, then confirm the whole list.
local function confirm_after(name, spoil)
  project(name)
  sweep(name)
  spoil()
  t.said = {}
  choose(listed)
  soon(function()
    return #sent > 0 or t.heard("nothing was deleted")
  end)
end

-- note.md names the orphan without linking it: the search reads it, and it counts for nothing
t.put("then-locked/note.md", { "orphan.png" })
confirm_after("then-locked", function()
  unreadable = "note.md"
end)
t.eq("check before the trash, unreadable referrer: nothing sent", sent, {})
t.eq("... and the message names the file", t.heard("could not be read: "), true)
t.eq("... by its name", t.heard("note.md"), true)
unreadable = nil

confirm_after("then-broken", function()
  broken = "orphan.png"
end)
t.eq("check before the trash, a provider that cannot plan: nothing sent", sent, {})
t.eq(
  "... and the message names the provider and the file",
  { t.heard("'markdown' for"), t.heard("orphan.png") },
  { true, true }
)
broken = nil

-- ── `:Filetree references` says that its count is a lower bound ───────────────
project("count")
unreadable = "index.md"
report.references(t.path("count/assets/used.png"))
soon(function()
  return t.heard("0 references")
end)
t.eq(
  "references: a lower bound is said",
  { t.heard("References may be missing"), t.heard("index.md") },
  { true, true }
)
unreadable = nil

-- ── the assets of a document that is deleted ──────────────────────────────────
---Classify `name`/index.md; the assets offered for deletion and those kept, with the reasons.
local function classify(name)
  local found
  assets.classify(t.path(name .. "/index.md"), {}, function(candidates)
    found = candidates
  end)
  soon(function()
    return found ~= nil
  end)
  local offered, kept = assets.split(found)
  return assets.basenames(offered), assets.basenames(kept), kept[1] and kept[1].keep_reason or ""
end

project("cascade")
local offered = classify("cascade")
t.eq("assets, all searched: the orphan of the document is offered", offered, { "used.png" })

project("cascade-locked")
t.put("cascade-locked/other.md", { "used.png" })
unreadable = "other.md"
local off, kept, why = classify("cascade-locked")
t.eq("assets, unreadable referrer: none offered", { off, kept }, { {}, { "used.png" } })
t.eq("... and the reason names the file", why:find("other.md", 1, true) ~= nil, true)
unreadable = nil

project("cascade-plan")
broken = "used.png"
off, kept, why = classify("cascade-plan")
t.eq("assets, a provider that cannot plan: none offered", { off, kept }, { {}, { "used.png" } })
t.eq(
  "... and the reason names the provider and the file",
  { why:find("'markdown' for", 1, true) ~= nil, why:find("used.png", 1, true) ~= nil },
  { true, true }
)
broken = nil

-- the meta of the engine, for other consumers
project("meta")
unreadable = "index.md"
local meta
usage.count({ t.path("meta/assets/used.png") }, { root = t.path("meta") }, function(_, m)
  meta = m
end)
soon(function()
  return meta ~= nil
end)
t.eq(
  "usage.count: incomplete, the file once",
  { meta.incomplete, vim.tbl_map(vim.fs.basename, meta.unreadable) },
  { true, { "index.md" } }
)
unreadable = nil

t.finish("refs_unused_blind_spec")
