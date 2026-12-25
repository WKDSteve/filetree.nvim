-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/refs_unused_limits_spec.lua -- what a search for users of a file cannot see, and what is done about
-- it where something is offered for deletion: with no project marker at all nothing is offered; the folders
-- that are not read (build, dist, target, vendor) are named; a ripgrep that runs out of time leaves the
-- answer incomplete, and no synchronous listing of the tree follows it. The trash is a stand-in, ripgrep's
-- timeout too; nothing leaves the scratch folder.
--
--   nvim --clean --headless -u NONE -l TESTS/refs_unused_limits_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

local listed ---@type table[]?
package.loaded["filetree.util.refs_picker"] = {
  pick = function(entries)
    listed = entries
  end,
}

local scan = require("filetree.refs.scan")
local ftfs = require("filetree.util.fs")
local refs = require("filetree.refs")
local assets = require("filetree.refs.assets")
local report = require("filetree.refs.report")
local project_root = require("filetree.features.infra.project_root")

local function setup_refs(extra)
  -- ripgrep may take seconds to start on a busy machine: out of time, nothing is found
  local base = { providers = { markdown = true }, scan = { timeout_ms = 30000 } }
  refs.setup(vim.tbl_deep_extend("force", base, extra or {}))
end
setup_refs()
require("filetree").adapter = function()
  return t.adapter
end

---@param cond fun(): boolean?
local function soon(cond)
  return (vim.wait(20000, cond, 5))
end

local function reset()
  project_root.clear_cache()
  t.said, listed = {}, nil
end

---The names on the list of `refs unused` for `dir`; nil when nothing is offered.
local function unused(dir)
  reset()
  report.unused(t.path(dir))
  soon(function()
    return listed ~= nil or t.heard("Nothing is offered") or t.heard("nothing is offered")
  end)
  if not listed then return nil end
  local out = vim.tbl_map(function(entry)
    return vim.fs.basename(entry.file)
  end, listed)
  table.sort(out)
  return out
end

---What the check before the trash hands to the dialog.
local function before_trash(rel)
  reset()
  local got
  refs.for_delete({ t.path(rel) }, nil, function(found, lower_bound, note)
    got = { count = #found, lower_bound = lower_bound, note = note or "" }
  end)
  soon(function()
    return got ~= nil
  end)
  return got
end

---The names of the assets of `rel` that would be offered, and why the first of the others is kept.
local function cascade(rel)
  reset()
  local found
  assets.classify(t.path(rel), {}, function(candidates)
    found = candidates
  end)
  soon(function()
    return found ~= nil
  end)
  local offered, kept = assets.split(found)
  return assets.basenames(offered), kept[1] and kept[1].keep_reason or ""
end

---@param text string
---@param part string
local function has(text, part)
  return text:find(part, 1, true) ~= nil
end

-- ── no project: the reference one level above ─────────────────────────────────
t.put("loose/note.md", { "![p](a/b/pic.png)", "![x](a/assets/shot.png)" })
t.put("loose/a/b/pic.png", { "PNG" })
t.put("loose/a/b/doc.md", { "text" })
t.put("loose/a/doc.md", { "![s](assets/shot.png)" })
t.put("loose/a/assets/shot.png", { "PNG" })

t.eq("no project: refs unused offers nothing", unused("loose/a/b"), nil)
t.eq(
  "... and names the reason and the folder",
  t.heard("no project found, searched only in " .. t.path("loose/a")),
  true
)

local offered, why = cascade("loose/a/doc.md")
t.eq("no project: the cascade offers no asset", offered, {})
t.eq("... and names the reason", has(why, "no project found, searched only in"), true)

local check = before_trash("loose/a/b/pic.png")
t.eq(
  "no project: the check before the trash says so",
  { check.lower_bound, has(check.note, "no project found, searched only in") },
  { true, true }
)

reset()
report.references(t.path("loose/a/b/pic.png"))
soon(function()
  return t.heard("references to")
end)
t.eq("a listing of references is as before", t.heard("no project found"), false)

setup_refs({ scan = { root = "cwd" } })
local before = vim.fn.getcwd()
vim.cmd.cd(vim.fn.fnameescape(t.path("loose/a/b")))
t.eq("scan.root = cwd is a configured limit, not a missing project", unused("loose/a/b"), {
  "pic.png",
})
vim.cmd.cd(vim.fn.fnameescape(before))
setup_refs()

-- ── folders that are not read ────────────────────────────────────────────────
t.put("p/package.json", { "{}" })
t.put("p/vendor/lib.md", { "![v](../assets/v.png)" })
t.put("p/pkg/build/out.md", { "" })
t.put("p/assets/v.png", { "PNG" })
t.put("p/doc.md", { "![v](assets/w.png)" })
t.put("p/assets/w.png", { "PNG" })

t.eq("build and vendor stay unread", unused("p/assets"), { "v.png" })
t.eq(
  "... and the result names them",
  t.heard("not searched (generated or third-party): pkg/build/, vendor/"),
  true
)
check = before_trash("p/assets/w.png")
t.eq("the check before the trash names them", has(check.note, "vendor/"), true)
offered = cascade("p/doc.md")
t.eq("the cascade names them", { offered, t.heard("vendor/") }, { { "w.png" }, true })

-- ── the check before the trash looks as wide as the other offers ─────────────
t.put("mono/package.json", { "{}" })
t.put("mono/sub/package.json", { "{}" })
t.put("mono/sub/img.png", { "PNG" })
t.put("mono/doc.md", { "![i](sub/img.png)" })
t.put("mono/sub/near.md", { "![i](img.png)" })
t.put("mono/dist/page.md", { "" })

check = before_trash("mono/sub/img.png")
t.eq("a user outside the package is found before the trash", check.count, 2)
t.eq("... and the widest project's unread folders are named", has(check.note, "dist/"), true)

-- ── the chooser says what was left out, as the plain question does ────────────
local asked ---@type string?
package.loaded["filetree.util.confirm_choice"] = function(question, _, cb)
  asked = question
  cb(nil)
end
local trash = require("filetree.features.fileops.trash")
trash.setup({ enabled = true, confirm = true }, t.adapter)
reset()
trash.delete_current({ paths = { t.path("p/assets/w.png") } })
soon(function()
  return asked ~= nil
end)
t.eq("the chooser names the unread folders", has(asked or "", "vendor/"), true)

-- ── a look for unread folders that runs out of time says so ──────────────────
local real_clock = scan.clock
local ticks = 0
scan.clock = function()
  ticks = ticks + 1
  return ticks * 1e9
end
t.eq(
  "cut short, nothing found: the folders are still named",
  has(scan.unread_note(t.path("p")) or "", "build/, dist/, target/ and vendor/"),
  true
)
scan.clock = real_clock

-- ── ripgrep runs out of time ─────────────────────────────────────────────────
if vim.fn.executable("rg") ~= 1 then
  print("  n/a  timeouts: no ripgrep here")
else
  t.put("slow/package.json", { "{}" })
  t.put("slow/assets/a.png", { "PNG" })
  t.put("slow/doc.md", { "![a](assets/a.png)" })
  t.put("slow/other.md", { "![a](assets/a.png)" })

  local real_spawn = scan.spawn_rg
  local answer = { code = 124, signal = 9, stdout = "", stderr = "" }
  scan.spawn_rg = function(_, _, on_done)
    vim.schedule(function()
      on_done(answer)
    end)
    return true
  end
  -- every listing of the project's tree, however it is made
  local listings = 0
  local real_collect, real_list_tree = ftfs.collect_recursive, scan.list_tree
  ftfs.collect_recursive = function(dir, ...)
    if vim.fs.normalize(dir) == t.path("slow") then listings = listings + 1 end
    return real_collect(dir, ...)
  end
  scan.list_tree = function(...)
    listings = listings + 1
    return real_list_tree(...)
  end

  t.eq("timeout: refs unused offers nothing", unused("slow/assets"), nil)
  t.eq("... and says why", t.heard("did not finish within"), true)

  check = before_trash("slow/assets/a.png")
  t.eq(
    "timeout: the check before the trash is incomplete",
    { check.lower_bound, has(check.note, "did not finish within") },
    { true, true }
  )

  offered, why = cascade("slow/doc.md")
  t.eq(
    "timeout: the cascade offers no asset",
    { offered, has(why, "did not finish within") },
    { {}, true }
  )

  answer = { code = 124, signal = 9, stdout = t.path("slow/other.md") .. "\n", stderr = "" }
  reset()
  local got
  scan.candidates(t.path("slow"), { "a.png" }, { "md" }, refs.config(), function(files, incomplete)
    got = { vim.tbl_map(vim.fs.basename, files), incomplete }
  end)
  soon(function()
    return got ~= nil
  end)
  t.eq("timeout: what was found by then is kept, as incomplete", got, { { "other.md" }, true })

  -- a rename: what was found is asked about first, also under "auto", and the question says why
  setup_refs({ on_rename = "auto" })
  local question, choices, default ---@type string?, string[]?, integer?
  package.loaded["filetree.util.confirm_choice"] = function(q, c, cb, opts)
    question, choices, default = q, c, opts and opts.default
    cb(nil)
  end
  reset()
  local done
  refs.prefetch({ t.path("slow/assets/a.png") }, { op = "rename" }).await(function(result)
    refs.handle_result(result, { [t.path("slow/assets/a.png")] = t.path("slow/assets/b.png") }, {
      op = "rename",
    }, function(applied)
      done = applied
    end)
  end)
  soon(function()
    return done ~= nil
  end)
  t.eq(
    "rename, search aborted: the question says that links may be missing",
    has(question or "", "aborted") and has(question or "", "links may be missing"),
    true
  )
  t.eq("... with Cancel as the default", choices and choices[default or 0], "Cancel")
  t.eq(
    "... and nothing is rewritten before the answer",
    t.cat("slow/other.md"),
    "![a](assets/a.png)"
  )
  setup_refs()

  -- the two passes of the second look: one out of time, the other unusable
  local mentions = require("filetree.refs.mentions")
  local run = 0
  scan.spawn_rg = function(_, _, on_done)
    run = run + 1
    local result = run == 1 and { code = 124, signal = 9, stdout = "", stderr = "" }
      or { code = 2, signal = 0, stdout = "", stderr = "rg: something else" }
    vim.schedule(function()
      on_done(result)
    end)
    return true
  end
  local blind
  mentions.search({ t.path("slow/assets/a.png") }, {
    doc = t.path("slow/doc.md"),
    root = t.path("slow"),
    link_root = t.path("slow"),
    cfg = refs.config(),
  }, function(_, reason)
    blind = reason or ""
  end)
  soon(function()
    return blind ~= nil
  end)
  t.eq("timeout: the second look stays incomplete", has(blind, "did not finish within"), true)

  t.eq("after a timeout the tree was never listed", listings, 0)

  scan.spawn_rg, ftfs.collect_recursive, scan.list_tree = real_spawn, real_collect, real_list_tree
end

t.finish("refs_unused_limits_spec")
