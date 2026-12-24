-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/trash_undo_taken_spec.lua -- `U` when something lies at the old place of the deleted item again:
-- it asks whether to replace that. Without a yes nothing is touched and the undo entry stays; with one,
-- what lies there goes to the trash with an undo entry of its own, or, where there is no trash for it, is
-- deleted once the item is back. The trash is a temporary XDG_DATA_HOME and `mv` is
-- done in-process, so this runs on any system.
--
--   nvim --clean --headless -u NONE -l TESTS/trash_undo_taken_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

vim.env.XDG_DATA_HOME = t.path("data")
vim.fn.mkdir(t.path("data/Trash/files"), "p")
vim.fn.mkdir(t.path("data/Trash/info"), "p")

local real_executable = vim.fn.executable
vim.fn.executable = function(name)
  if name == "gio" then return 0 end
  return real_executable(name)
end
local mv_fails, after_mv = false, nil
local xdg = require("filetree.features.fileops.trash.xdg")
-- the trash is never the system's: what is sent goes into the temporary one, as `send_how` says
local platform = require("filetree.features.fileops.trash.platform")
local has_trash, send_how, sent = false, "takes", {}
platform.has_trash = function()
  return has_trash
end
platform.send = function(path, cb)
  sent[#sent + 1] = path
  if send_how == "raises" then error("no program") end
  if send_how ~= "refuses" then
    local item = assert(xdg.reserve(path))
    assert(vim.uv.fs_rename(path, item.file))
  end
  vim.schedule(function()
    cb({ ok = send_how == "takes", err = send_how ~= "takes" and "trash: no" or nil })
  end)
end
package.loaded["lib.nvim.cross.run_argv"] = {
  run_async_captured = function(argv, on_done)
    local ok = not mv_fails and vim.uv.fs_rename(argv[2], argv[3]) == true
    if after_mv then after_mv() end
    on_done(ok, "", ok and 0 or 1, ok and "" or "mv: no")
  end,
}

-- the shared dialog, answered with `yes`
local asked, yes = {}, false
package.loaded["filetree.util.confirm"] = function(o)
  asked[#asked + 1] = o
  o.on_choice(yes)
end
local real_uis = vim.api.nvim_list_uis
local function with_ui(there)
  vim.api.nvim_list_uis = function()
    return there and { {} } or {}
  end
end

local undo = require("filetree.features.fileops.trash.undo")

---`rel` with the content "OLD" goes to the trash, as a tool of the XDG trash does it.
local function trash(rel)
  local name = vim.fs.basename(rel)
  t.put(rel, { "OLD" })
  local before = undo.before(t.path(rel))
  assert(vim.uv.fs_rename(t.path(rel), t.path("data/Trash/files/" .. name)))
  t.put("data/Trash/info/" .. name .. ".trashinfo", {
    "[Trash Info]",
    "Path=" .. require("filetree.features.fileops.trash.xdg").encode(t.path(rel)),
    "DeletionDate=" .. os.date("%Y-%m-%dT%H:%M:%S"),
  })
  undo.record(t.path(rel), before)
  undo.last().platform = "linux"
end
---Press `U`; what came of it, `nil` when it never answered.
local function press()
  local got
  asked, t.said = {}, {}
  undo.restore_last(function(ok)
    got = ok
  end)
  vim.wait(5000, function()
    return not undo.busy()
  end, 5)
  return got
end
local function in_trash(name)
  return vim.fn.filereadable(t.path("data/Trash/files/" .. name)) == 1
end

-- ── nothing in the way: no question ───────────────────────────────────────────
with_ui(true)
trash("p/free")
t.eq("a free place: restored", { press(), t.cat("p/free"), #asked }, { true, "OLD", 0 })

-- ── declined ──────────────────────────────────────────────────────────────────
trash("p/file")
t.put("p/file", { "NEW" })
yes = false
t.eq("a taken place, declined: not restored", press(), false)
t.eq("... it asked once", #asked, 1)
t.eq("... naming the file", asked[1] and asked[1].body[1]:find("p/file", 1, true) ~= nil, true)
t.eq("... what lies there is untouched", t.cat("p/file"), "NEW")
t.eq("... the deleted one is still in the trash", in_trash("file"), true)
t.eq("... and still the next to undo", (undo.last() or {}).original_path, t.path("p/file"))
t.eq("... and it is said", t.heard("still in the trash"), true)
t.eq("... no restore waits or runs", undo.busy(), false)

-- ── no UI ─────────────────────────────────────────────────────────────────────
with_ui(false)
yes = true
t.eq("without a UI: declined", press(), false)
t.eq("... without a question", #asked, 0)
t.eq(
  "... nothing is lost",
  { t.cat("p/file"), in_trash("file"), #undo.history() },
  { "NEW", true, 1 }
)
with_ui(true)

-- ── accepted, and there is no trash for what lies there ───────────────────────
-- ── ... and the restore fails ───────────────────────────────────────────
mv_fails = true
t.eq("accepted, but the restore fails: not restored", press(), false)
t.eq("... what lay there is back", { t.cat("p/file"), t.ls("p") }, { "NEW", { "file", "free" } })
t.eq("... the undo entry stays", { in_trash("file"), #undo.history() }, { true, 1 })
-- somebody writes there while the restore fails: neither is lost
after_mv = function()
  t.put("p/file", { "THIRD" })
end
t.eq("... and with a third version there by then", press(), false)
local versions = {}
for _, name in ipairs(t.ls("p")) do
  if vim.startswith(name, "file") then versions[#versions + 1] = t.cat("p/" .. name) end
end
table.sort(versions)
t.eq("... both stay", versions, { "NEW", "THIRD" })
t.eq("... and it is said where", t.heard(".replaced-"), true)
mv_fails, after_mv = false, nil
for _, name in ipairs(t.ls("p")) do
  if name:find(".replaced-", 1, true) then vim.fn.delete(t.path("p/" .. name)) end
end

-- ── ... and the restore works ──────────────────────────────────────────────────────────────────
t.eq("accepted: restored", press(), true)
t.eq("... the question said for good", asked[1].question:find("for good", 1, true) ~= nil, true)
t.eq("... nothing was sent to a trash", sent, {})
t.eq("... in the place of the other", t.cat("p/file"), "OLD")
t.eq("... nothing is left beside it", t.ls("p"), { "file", "free" })
t.eq("... and the entry left the history", #undo.history(), 0)

trash("p/name")
t.put("p/name/inner", { "IN" })
yes = false
t.eq("a folder in the way, declined: it stays", { press(), t.cat("p/name/inner") }, { false, "IN" })
yes = true
t.eq("... accepted: the file is back", { press(), t.cat("p/name") }, { true, "OLD" })

-- ── accepted, and what lies there goes to the trash ───────────────────────────
has_trash = true
---The names in the folder "q", without the time in them.
local function q()
  return vim.tbl_map(function(name)
    return (name:gsub("%d%d%d%d%-%d%d%-%d%d %d%d%.%d%d%.%d%d", "T"))
  end, t.ls("q"))
end
trash("q/note.md")
t.put("q/note.md", { "NEW" })
t.eq("a trash: restored", press(), true)
t.eq("... the question said so", asked[1].question:find("goes to the trash", 1, true) ~= nil, true)
t.eq("... the deleted one is back in its place, alone", { t.cat("q/note.md"), q() }, {
  "OLD",
  { "note.md" },
})
t.eq("... the other one is the next to undo", #undo.history(), 1)
t.eq("the next U brings it back, without a question", { press(), #asked }, { true, 0 })
t.eq("... beside the first", q(), { "note (replaced T).md", "note.md" })
t.eq("... neither changed", { t.cat("q/" .. t.ls("q")[1]), t.cat("q/note.md") }, { "NEW", "OLD" })
t.eq("... and that is the end: no loop", { press(), #undo.history() }, { false, 0 })
vim.fn.delete(t.path("q/" .. t.ls("q")[1]))

---Trash "q/note.md" once more, with "NEW" in its place.
local function again()
  trash("q/note.md")
  t.put("q/note.md", { "NEW" })
end
again()
for _, how in ipairs({ "refuses", "raises" }) do
  send_how = how
  t.eq("the trash " .. how .. ": not restored", press(), false)
  t.eq("... what lies there stays, under its name", { t.cat("q/note.md"), q() }, {
    "NEW",
    { "note.md" },
  })
  t.eq("... the deleted one is in the trash, the next to undo", {
    in_trash("note.md"),
    #undo.history(),
  }, { true, 1 })
end
t.eq("... and it is said", t.heard("did not take"), true)

-- the program reports a failure, but took it
send_how = "takes and fails"
t.eq("the trash took it but reports a failure: not restored", press(), false)
t.eq("... both can be undone", #undo.history(), 2)
send_how = "takes"
t.eq("... the one", { press(), #asked, #t.ls("q") }, { true, 0, 1 })
t.eq("... and the other", { press(), t.cat("q/note.md"), #t.ls("q") }, { true, "OLD", 2 })
vim.fn.delete(t.path("q/" .. t.ls("q")[1]))

-- the item cannot be brought back: its file in the trash is gone
again()
vim.fn.delete(t.path("data/Trash/files/note.md"))
t.eq("the restore fails: said", press(), false)
t.eq("... what lay there is back under its name", { t.cat("q/note.md"), q() }, {
  "NEW",
  { "note.md" },
})
t.eq("... and only the first entry is there", #undo.history(), 1)
-- neither way back works
mv_fails = true
t.eq("... nothing comes back from the trash: said", { press(), t.heard("undo again") }, {
  false,
  true,
})
mv_fails = false
t.eq("... what lay there is the next to undo", { press(), t.cat("q/" .. t.ls("q")[1]) }, {
  true,
  "NEW",
})

vim.api.nvim_list_uis = real_uis
t.finish("trash_undo_taken_spec")
