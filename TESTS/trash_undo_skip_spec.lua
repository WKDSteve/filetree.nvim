-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/trash_undo_skip_spec.lua -- `U` when the old place of the last delete is taken, with deletes before
-- it: "Skip" goes on with the one before; the skipped one stays in the history and is reached again. The
-- trash is a temporary XDG_DATA_HOME and `mv` is done in-process, so this runs on any system.
--
--   nvim --clean --headless -u NONE -l TESTS/trash_undo_skip_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

vim.env.XDG_DATA_HOME = t.path("data")
local real_executable = vim.fn.executable
vim.fn.executable = function(name)
  if name == "gio" then return 0 end
  return real_executable(name)
end
package.loaded["lib.nvim.cross.run_argv"] = {
  run_async_captured = function(argv, on_done)
    local ok = vim.uv.fs_rename(argv[2], argv[3]) == true
    on_done(ok, "", ok and 0 or 1, "")
  end,
}
local platform = require("filetree.features.fileops.trash.platform")
platform.send = function()
  error("nothing is to be sent to a trash here")
end

-- both dialogs: the one with three buttons, answered from `answers`, and the yes/no one, answered No
local asked, answers = {}, {}
package.loaded["filetree.util.confirm_choice"] = function(question, choices, cb)
  asked[#asked + 1] = { question = question, choices = choices }
  cb(table.remove(answers, 1))
end
package.loaded["filetree.util.confirm"] = function(o)
  asked[#asked + 1] = { question = o.question }
  o.on_choice(false)
end
vim.api.nvim_list_uis = function()
  return { {} }
end

local undo = require("filetree.features.fileops.trash.undo")
local xdg = require("filetree.features.fileops.trash.xdg")

---`rel` with its own name as content goes to the trash.
local function trash(rel)
  t.put(rel, { rel })
  local before = undo.before(t.path(rel))
  assert(vim.uv.fs_rename(t.path(rel), assert(xdg.reserve(t.path(rel))).file))
  undo.record(t.path(rel), before)
  undo.last().platform = "linux"
end
---Press `U` and answer with `...`: whether something came back, and what (relative).
local function press(...)
  asked, answers, t.said = {}, { ... }, {}
  local ok, which
  undo.restore_last(function(o, _, entry)
    ok, which = o, entry and entry.original_path:sub(#t.work + 2)
  end)
  return { ok, which }
end
local function history()
  return vim.tbl_map(function(e)
    return e.original_path:sub(#t.work + 2)
  end, undo.history())
end

trash("p/oldest")
trash("p/middle")
trash("p/newest")
t.put("p/newest", { "NEW" })

t.eq("dismissed: nothing comes back", press(), { false, "p/newest" })
t.eq("... No is the first button, the focused one", asked[1].choices, { "No", "Yes", "Skip" })
t.eq(
  "... the question names what Skip brings",
  asked[1].question:find("p/middle", 1, true) ~= nil,
  true
)
t.eq("... the history is as it was", history(), { "p/newest", "p/middle", "p/oldest" })
t.eq("No: the same", { press("No"), #history() }, { { false, "p/newest" }, 3 })

t.eq("Skip: the one before comes back", press("Skip"), { true, "p/middle" })
t.eq("... with its content", t.cat("p/middle"), "p/middle")
t.eq("... what lies at the place of the skipped one is untouched", t.cat("p/newest"), "NEW")
t.eq("... the skipped one is still there, and first", history(), { "p/newest", "p/oldest" })
t.eq("... no restore waits or runs", undo.busy(), false)

t.put("p/oldest", { "NEW" })
t.eq("both places taken, both skipped or declined: nothing comes back", press("Skip"), {
  false,
  "p/oldest",
})
t.eq("... the last one offers no Skip", { #asked, asked[2].choices }, { 2 })
t.eq("... and both stay", history(), { "p/newest", "p/oldest" })

vim.fn.delete(t.path("p/newest"))
t.eq("its place free again: the skipped one comes back", press(), { true, "p/newest" })
t.eq("... without a question", { #asked, t.cat("p/newest") }, { 0, "p/newest" })
t.eq("... the other one is left", history(), { "p/oldest" })

-- two deletes from one place, and one before them from another
trash("p/other")
trash("p/twice")
trash("p/twice")
t.put("p/twice", { "NEW" })
t.eq("Skip passes every delete from the taken place", press("Skip"), { true, "p/other" })
t.eq("... after one question", #asked, 1)
t.eq("... both stay", history(), { "p/twice", "p/twice", "p/oldest" })

t.finish("trash_undo_skip_spec")
