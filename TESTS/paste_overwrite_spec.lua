-- TESTS/paste_overwrite_spec.lua -- "Overwrite" never costs a file that nothing takes the place of.
--
--   nvim --clean --headless -u NONE -l TESTS/paste_overwrite_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
require("filetree.refs").setup({ enabled = false })
local copy_move = require("filetree.features.fileops.copy_move")
copy_move.setup({ enabled = true, use_safety = false, keymaps = {} }, t.adapter)

---Stage `from` (copy or cut), paste it at `to`, answer a collision with `answer`.
local function paste(op, from, to, answer, between)
  copy_move.clear()
  t.said = {}
  t.answer = answer
  t.at(from)
  copy_move.stage(op)
  if between then between() end
  t.at(to)
  copy_move.paste()
end

-- ── the folder the file already lies in ───────────────────────────────────────

t.put("same/a.txt", { "A" })
paste("copy", "same/a.txt", "same/a.txt", "Overwrite")
t.eq("copy onto itself: the file is still there", t.cat("same/a.txt"), "A")
paste("cut", "same/a.txt", "same/a.txt", "Overwrite")
t.eq("cut onto itself: the file is still there", t.cat("same/a.txt"), "A")
t.eq("cut onto itself: it says why nothing moved", t.heard("already there"), true)
paste("copy", "same/a.txt", "same/a.txt", "Keep both")
t.eq("copy onto itself: Keep both still duplicates", t.ls("same"), { "a (2).txt", "a.txt" })
t.finish("paste_overwrite_spec")
