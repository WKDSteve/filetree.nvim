-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, duplicate-set-field
-- TESTS/confirm_cancel_key_spec.lua -- the letter of the way out ("Cancel", "No", ...) of a button dialog picks the way
-- out and nothing else, and `d` picks no button. Real keys on the real dialog; the same with any lib.nvim, because
-- filetree marks the letters itself.
--
--   nvim --clean --headless -u NONE -l TESTS/confirm_cancel_key_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
package.loaded["filetree.util.confirm_choice"] = nil -- the real one here

local kit = require("lib.nvim.ui.kit.confirm")
local confirm_choice = require("filetree.util.confirm_choice")
vim.notify = function() end

local function opened()
  return vim.wait(5000, function()
    return kit.is_open()
  end, 5)
end
---Press `key` on the open dialog; what is still open afterwards is dismissed.
local function press(key)
  vim.api.nvim_feedkeys(vim.keycode(key), "xt", false)
  vim.wait(20)
  if kit.is_open() then kit.cancel() end
  vim.wait(20)
end

--- An unprompted question (`dialog.ask`) ignores letters for 500 ms after it opens.
local UNPROMPTED = { unprompted = true }
local function past_grace()
  vim.wait(550)
end

---What `key` answers in the dialog of `choices` (nil: nothing).
local function answer(choices, key, opts)
  local got
  confirm_choice("?", choices, function(choice)
    got = choice
  end, opts)
  assert(opened(), "no dialog")
  if opts then past_grace() end
  press(key)
  return got
end

---@param keys table<string, string>  key -> the button it picks, "" for none
---@param opts? { unprompted: boolean }  as the caller of the plugin passes it
local function check(choices, keys, opts)
  for key, label in pairs(keys) do
    t.eq(
      ("{ %s }: `%s`"):format(table.concat(choices, " | "), key),
      answer(choices, key, opts) or "",
      label
    )
  end
end

check({ "Create", "Cancel" }, { c = "Cancel", r = "Create", a = "" })
check(
  { "Delete all at once", "Confirm individually", "Cancel" },
  { c = "Cancel", e = "Delete all at once", o = "Confirm individually", d = "", a = "" },
  UNPROMPTED
)
check(
  { "Delete + remove refs", "Inspect first", "Delete, keep refs", "Cancel" },
  {
    c = "Cancel",
    e = "Delete + remove refs",
    i = "Inspect first",
    t = "Delete, keep refs",
    d = "",
  },
  UNPROMPTED
)
check({ "Overwrite", "Keep both", "Cancel" }, { c = "Cancel", o = "Overwrite" }, UNPROMPTED)
check({ "Append a number", "Enter a new name", "Cancel" }, { c = "Cancel", a = "Append a number" })
check(
  { "Overwrite", "Keep both", "Skip", "Cancel" },
  { c = "Cancel", o = "Overwrite", k = "Keep both", s = "Skip" }
)
check({ "One zip each", "One zip for all", "Cancel" }, { c = "Cancel", o = "One zip each" })
check({ "Copy", "Abbrechen" }, { a = "Abbrechen", c = "Copy" })
check({ "Name it", "Nein" }, { n = "Nein", a = "Name it" })
check({ "No", "Yes", "Skip" }, { n = "No", y = "Yes", s = "Skip" })

-- ── move into a folder that is not there ─────────────────────────────────────
t.put("from/a", { "A" })
t.at("from/a")
local move = require("filetree.features.fileops.move")
move.setup({ enabled = true, use_safety = false, keymap = false }, t.adapter)
move.move(t.path("new") .. "/") -- the slash: a folder, not a new name
assert(opened(), "move did not ask")
press("c")
t.eq("move: `c` creates no folder", vim.uv.fs_stat(t.path("new")), nil)
t.eq("... and moves nothing", t.ls("from"), { "a" })

-- ── `d` on several ───────────────────────────────────────────────────────────
local platform = require("filetree.features.fileops.trash.platform")
platform.available = function()
  return true
end
local sent = 0
platform.send = function(_, cb)
  sent = sent + 1
  cb({ ok = false, error = "stand-in" })
end
platform.send_batch = function(paths, cb)
  sent = sent + #paths
  cb(vim.tbl_map(function()
    return { ok = false, error = "stand-in" }
  end, paths))
end
local trash = require("filetree.features.fileops.trash")
trash.setup({ enabled = true, confirm = true }, t.adapter)
t.put("several/a", { "A" })
t.put("several/b", { "B" })
for _, key in ipairs({ "d", "c" }) do
  trash.delete_current({ paths = { t.path("several/a"), t.path("several/b") } })
  assert(opened(), "`d` on several did not ask")
  past_grace()
  press(key)
  t.eq("`d` on several, then `" .. key .. "`: nothing is sent to the trash", sent, 0)
end

t.finish("confirm_cancel_key_spec")
