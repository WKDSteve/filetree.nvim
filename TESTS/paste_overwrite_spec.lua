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

-- ── a link pasted where the file it points to lies ────────────────────────────

if vim.fn.has("win32") == 0 then
  t.put("file/real", { "DATA" })
  t.put("link/other", { "" })
  assert(vim.uv.fs_symlink("../file/real", t.path("link/real")))
  paste("cut", "link/real", "file", "Skip")
  t.eq(
    "a link cut onto its target asks first: the file keeps its content",
    t.cat("file/real"),
    "DATA"
  )
  t.eq("... and Skip leaves the link where it was", t.cat("link/real"), "DATA")

  -- two names that differ in case only are one entry on some file systems and two on others
  t.put("case/readme", { "small" })
  if not vim.uv.fs_stat(t.path("case/README")) then
    t.put("case/README", { "BIG" })
    local case_clash = require("filetree.util.case_clash")
    t.eq(
      "README is not readme where both can exist",
      case_clash.is_alias(t.path("case/readme"), t.path("case/README")),
      false
    )
  end
end

t.finish("paste_overwrite_spec")
