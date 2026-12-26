-- TESTS/swapped_while_asked_spec.lua -- what a question was about is all that is deleted for good or overwritten:
-- something else put at the path while the question is open stays, and it is said why.
--
--   nvim --clean --headless -u NONE -l TESTS/swapped_while_asked_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
require("filetree.refs").setup({ enabled = false })

local meanwhile ---@type fun()?  runs while the question is open
local function answered()
  local run = meanwhile
  meanwhile = nil
  if run then run() end
end
package.loaded["filetree.util.confirm"] = function(opts)
  answered()
  opts.on_choice(true)
end
package.loaded["filetree.util.confirm_typed"] = function(_, _, cb)
  answered()
  cb(true)
end
package.loaded["filetree.util.confirm_choice"] = function(_, _, cb)
  answered()
  cb(t.answer)
end

local marked = {} ---@type string[]
local features = require("filetree.features")
local real_load = features.load
features.load = function(name)
  if name ~= "marks" then return real_load(name) end
  return true,
    {
      count = function()
        return #marked
      end,
      get_marked = function()
        return marked
      end,
      clear_all = function() end,
    }
end

---Another entry at `rel`. The old one is renamed away, not removed: its file number cannot be used again.
local function swap(rel, lines)
  assert(vim.uv.fs_rename(t.path(rel), t.path(rel .. ".away")))
  t.put(rel, lines)
end

-- ── delete for good ───────────────────────────────────────────────────────────

local trash = require("filetree.features.fileops.trash")
trash.setup({ enabled = true, confirm = true, mode = "permanent" }, t.adapter)

---Delete `rels` for good and wait until `heard` was said.
local function delete(rels, heard)
  t.said = {}
  trash.delete_current({ paths = vim.tbl_map(t.path, rels) })
  vim.wait(5000, function()
    return t.heard(heard)
  end, 5)
end

t.put("one/x", { "ASKED" })
meanwhile = function()
  swap("one/x", { "ANOTHER FILE" })
end
delete({ "one/x" }, "Not deleted")
t.eq("one file, swapped while asked: it stays", t.cat("one/x"), "ANOTHER FILE")
t.eq("... and it is said why", t.heard("not what the question was about"), true)

t.put("dir/d/old", { "1" })
meanwhile = function()
  assert(vim.uv.fs_rename(t.path("dir/d"), t.path("dir/away")))
  t.put("dir/d/new", { "2" })
end
delete({ "dir/d" }, "Not deleted")
t.eq("a folder, swapped while asked: it stays", t.cat("dir/d/new"), "2")

t.put("same/x", { "X" })
delete({ "same/x" }, "Permanently deleted")
t.eq("nothing swapped: deleted", t.cat("same/x"), nil)

t.put("all/a", { "A" })
t.put("all/b", { "B" })
t.answer = "Delete all at once"
local asked = 0
meanwhile = function()
  asked = asked + 1
  -- while the word is typed, which comes after the chooser
  meanwhile = function()
    swap("all/b", { "ANOTHER FILE" })
  end
end
delete({ "all/a", "all/b" }, "Permanently deleted")
t.eq("all at once: both questions came", { asked, meanwhile }, { 1, nil })
t.eq("... the untouched file is deleted", t.cat("all/a"), nil)
t.eq("... the swapped one stays", t.cat("all/b"), "ANOTHER FILE")

-- ── "Overwrite" for a batch ───────────────────────────────────────────────────

local copy_move = require("filetree.features.fileops.copy_move")
copy_move.setup({ enabled = true, use_safety = false, keymaps = {} }, t.adapter)
local move = require("filetree.features.fileops.move")
move.setup({ enabled = true, use_safety = false, keymap = false }, t.adapter)

---`a` and `c` are in the way when asked; `b` appears and `c` is swapped before the answer.
local function lay_out(dir)
  for _, name in ipairs({ "a", "b", "c" }) do
    t.put(dir .. "/from/" .. name, { "NEW " .. name })
  end
  t.put(dir .. "/to/a", { "OLD a" })
  t.put(dir .. "/to/c", { "OLD c" })
  marked = { t.path(dir .. "/from/a"), t.path(dir .. "/from/b"), t.path(dir .. "/from/c") }
  t.said, t.answer = {}, "Overwrite"
  meanwhile = function()
    t.put(dir .. "/to/b", { "APPEARED" })
    swap(dir .. "/to/c", { "SWAPPED" })
  end
end

local function check(what, dir)
  t.eq(what .. ": what was asked about is replaced", t.cat(dir .. "/to/a"), "NEW a")
  t.eq(what .. ": what appeared since stays", t.cat(dir .. "/to/b"), "APPEARED")
  t.eq(what .. ": what was swapped since stays", t.cat(dir .. "/to/c"), "SWAPPED")
  t.eq(
    what .. ": both sources stay",
    { t.cat(dir .. "/from/b"), t.cat(dir .. "/from/c") },
    { "NEW b", "NEW c" }
  )
  t.eq(what .. ": and it is said why", t.heard("Not overwritten"), true)
end

lay_out("paste")
copy_move.clear()
t.at("paste/from/a")
copy_move.stage("cut")
t.at("paste/to")
copy_move.paste()
check("paste", "paste")

lay_out("move")
move.move(t.path("move/to"))
check("move", "move")

features.load = real_load
t.finish("swapped_while_asked_spec")
