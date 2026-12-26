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

-- ── nothing arrives: the old file stays ───────────────────────────────────────

local function gone(rel)
  return function()
    vim.fn.delete(t.path(rel), "rf")
  end
end
t.put("from/a.txt", { "NEW" })
t.put("to/a.txt", { "OLD" })
paste("copy", "from/a.txt", "to", "Overwrite", gone("from/a.txt"))
t.eq("copy of a file that is gone: the target stays", t.cat("to/a.txt"), "OLD")
t.put("from/a.txt", { "NEW" })
paste("cut", "from/a.txt", "to", "Overwrite", gone("from/a.txt"))
t.eq("cut of a file that is gone: the target stays", t.cat("to/a.txt"), "OLD")

-- the folder to be replaced holds what is being moved
t.put("n/d/d/inner", { "IN" })
paste("cut", "n/d/d", "n", "Overwrite")
t.eq("a folder over the one it lies in: nothing is lost", t.cat("n/d/d/inner"), "IN")

t.put("from/a.txt", { "NEW" })
paste("copy", "from/a.txt", "to", "Overwrite")
t.eq("Overwrite replaces", t.cat("to/a.txt"), "NEW")
t.eq("... and leaves nothing beside it", t.ls("to"), { "a.txt" })

-- the write ends with an error although the file has arrived: it is the only copy by then
local conflict = require("filetree.util.conflict")
t.put("raise/new", { "NEW" })
t.put("raise/to/f", { "OLD" })
local replaced, why = conflict.replace(t.path("raise/to/f"), function()
  assert(vim.uv.fs_rename(t.path("raise/new"), t.path("raise/to/f")))
  error("after the move")
end, t.path("raise/new"))
t.eq("an error after the move: what was moved stays", t.cat("raise/to/f"), "NEW")
t.eq("... the old version as well", #t.ls("raise/to"), 2)
t.eq(
  "... and it is said where",
  { replaced, tostring(why):find("old version is at", 1, true) ~= nil },
  { false, true }
)

-- a folder link in the way: the link makes room, what it points to is not touched
t.put("pointed/inner", { "IN" })
t.put("src/lnk/x", { "X" })
vim.fn.mkdir(t.path("over"))
assert(vim.uv.fs_symlink(t.path("pointed"), t.path("over/lnk"), { junction = true }))
paste("copy", "src/lnk", "over", "Overwrite")
t.eq("a folder over a folder link replaces the link", t.cat("over/lnk/x"), "X")
t.eq("... not what it points to", t.ls("pointed"), { "inner" })

local move = require("filetree.features.fileops.move")
move.setup({ enabled = true, use_safety = false, keymap = false }, t.adapter)
t.put("to/a.txt", { "OLD" })
t.answer = "Overwrite"
t.at("from/a.txt")
local mutate = require("filetree.util.mutate")
local real_move = mutate.move
mutate.move = function()
  return false, "EACCES: permission denied"
end
move.move(t.path("to"))
mutate.move = real_move
t.eq("move that fails: the target stays", t.cat("to/a.txt"), "OLD")
move.move(t.path("to"))
t.eq("move with Overwrite replaces", t.cat("to/a.txt"), "NEW")
t.eq("... and leaves nothing beside it either", t.ls("to"), { "a.txt" })

-- ── something is mounted in what would be replaced ─────────────────────────────

if vim.uv.os_uname().sysname ~= "Linux" then
  print("n/a  mount points are read from /proc/self/mountinfo, which is Linux")
else
  local xdg = require("filetree.features.fileops.trash.xdg")
  local real_list = xdg.MOUNTINFO
  xdg.MOUNTINFO = t.path("mountinfo")
  local function mounted(rel)
    local point = t.path(rel):gsub(" ", "\\040")
    vim.fn.writefile({ "30 1 0:1 / " .. point .. " rw - tmpfs tmpfs rw" }, xdg.MOUNTINFO)
  end

  local cases = {
    { "a mount below it", "mt/to/name/in", "mt/to/name/in/data", "mounted below it" },
    { "a mount point", "mt/to/name", "mt/to/name/in/data", "it is a mount point" },
    { "a file that is a mount point", "mt/to/name", "mt/to/name", "it is a mount point" },
  }
  for _, case in ipairs(cases) do
    local what, point, data, says = case[1], case[2], case[3], case[4]
    for _, op in ipairs({ "copy", "cut", "move" }) do
      vim.fn.delete(t.path("mt"), "rf")
      t.put("mt/from/name", { "NEW" })
      t.put(data, { "MOUNTED" })
      mounted(point)
      if op == "move" then
        t.said, t.answer = {}, "Overwrite"
        t.at("mt/from/name")
        move.move(t.path("mt/to"))
      else
        paste(op, "mt/from/name", "mt/to", "Overwrite")
      end
      t.eq(
        ("%s, %s: the target and the source stay"):format(what, op),
        { t.cat(data), t.cat("mt/from/name"), t.ls("mt/to") },
        { "MOUNTED", "NEW", { "name" } }
      )
      t.eq("... and it is said why", t.heard(says), true)
    end
  end

  -- the other way of replacing, for a program that answers later
  t.put("mt/later/name/in/data", { "MOUNTED" })
  mounted("mt/later/name/in")
  local ran, answer = false, nil
  conflict.replace_async(t.path("mt/later/name"), function(done)
    ran = true
    done(true)
  end, function(ok, err)
    answer = { ok, tostring(err):find("mounted below it", 1, true) ~= nil }
  end)
  t.eq(
    "replace_async: nothing is started",
    { ran, answer, t.cat("mt/later/name/in/data"), t.ls("mt/later") },
    { false, { false, true }, "MOUNTED", { "name" } }
  )

  -- a link to a mount point is only a link
  vim.fn.delete(t.path("mt"), "rf")
  t.put("mt/from/name", { "NEW" })
  t.put("mt/point/data", { "MOUNTED" })
  vim.fn.mkdir(t.path("mt/to"), "p")
  assert(vim.uv.fs_symlink(t.path("mt/point"), t.path("mt/to/name")))
  mounted("mt/point")
  paste("copy", "mt/from/name", "mt/to", "Overwrite")
  t.eq(
    "a link to a mount point is replaced, what it points at stays",
    { t.cat("mt/to/name"), t.cat("mt/point/data") },
    { "NEW", "MOUNTED" }
  )

  mounted("mt/elsewhere")
  t.put("mt/from/other/a", { "NEW" })
  t.put("mt/to/other/b", { "OLD" })
  paste("copy", "mt/from/other", "mt/to", "Overwrite")
  t.eq("nothing mounted there: replaced", t.ls("mt/to/other"), { "a" })
  xdg.MOUNTINFO = real_list
end

-- ── two items of one name ─────────────────────────────────────────────────────

t.put("one/init.lua", { "ONE" })
t.put("two/init.lua", { "TWO" })
t.put("both/init.lua", { "OLD" })
local marked = { t.path("one/init.lua"), t.path("two/init.lua") }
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
paste("cut", "one", "both", "Overwrite")
t.eq("paste: the first item is not overwritten by the second", t.cat("both/init.lua"), "ONE")
t.eq("... which stays where it was", t.cat("two/init.lua"), "TWO")
t.put("one/init.lua", { "ONE" })
t.put("both/init.lua", { "OLD" })
move.move(t.path("both"))
t.eq("move: the first item is not overwritten by the second", t.cat("both/init.lua"), "ONE")
t.eq("... which stays where it was, too", t.cat("two/init.lua"), "TWO")

-- names that differ in case only: one target where the file system folds case, two where it does not
local folds = vim.uv.fs_stat(t.path("ONE")) ~= nil
local function two_cases()
  vim.fn.delete(t.path("mixed"), "rf")
  t.put("one/README", { "BIG" })
  t.put("two/readme", { "small" })
  t.put("mixed/readme", { "OLD" })
end
marked = { t.path("one/README"), t.path("two/readme") }
two_cases()
paste("copy", "one", "mixed", "Overwrite")
t.eq("paste: README is not overwritten by readme", t.cat("mixed/README"), "BIG")
t.eq("... both land where both can exist", #t.ls("mixed"), folds and 1 or 2)
two_cases()
move.move(t.path("mixed"))
t.eq("move: README is not overwritten by readme", t.cat("mixed/README"), "BIG")
t.eq(
  "... readme has moved only where both can exist",
  t.cat("two/readme"),
  folds and "small" or nil
)
features.load = real_load

-- ── something else staged while the reference scan still runs ─────────────────

local refs = require("filetree.refs")
local real_prefetch, go = refs.prefetch, nil
refs.prefetch = function(paths, ctx)
  local handle = real_prefetch(paths, ctx)
  return {
    await = function(cb)
      go = function()
        handle.await(cb)
      end
    end,
  }
end
t.put("late/first", { "1" })
t.put("late/second", { "2" })
vim.fn.mkdir(t.path("late/to"))
paste("cut", "late/first", "late/to")
local first_paste = go
t.at("late/second")
copy_move.stage("copy")
first_paste()
refs.prefetch = real_prefetch
t.eq("the paste takes what was staged when it was asked for", t.ls("late/to"), { "first" })
t.at("late/to")
copy_move.paste()
t.eq(
  "... and what was staged since is still there to paste",
  t.ls("late/to"),
  { "first", "second" }
)

t.finish("paste_overwrite_spec")
