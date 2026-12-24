-- TESTS/safety_backup_spec.lua -- the backups the safety feature makes before a destructive operation.
--
--   nvim --clean --headless -u NONE -l TESTS/safety_backup_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
local backup = require("filetree.features.infra.safety.backup")
backup.init({ backup_dir = t.path("backups"), max_backups = 5 })

-- one second for both: the clock must not decide this spec
local real_date = os.date
os.date = function()
  return "20260101_120000"
end
t.put("a/init.lua", { "A" })
t.put("b/init.lua", { "B" })
backup.create(t.path("a/init.lua"))
backup.create(t.path("b/init.lua"))
os.date = real_date
---What the backups hold, sorted; `only`: just those whose first line begins with it.
local function held(only)
  local out = {}
  for _, file in ipairs(backup.list()) do
    local line = vim.fn.isdirectory(file) == 0 and vim.fn.readfile(file)[1] or ""
    if line ~= "" and vim.startswith(line, only or "") then out[#out + 1] = line end
  end
  table.sort(out)
  return out
end
t.eq("two files of one name in one second: both are kept", held(), { "A", "B" })

-- ── max_backups counts per file ───────────────────────────────────────────────

---Back `rel` up as `line` at the time `at`.
local function back_up(rel, line, at)
  t.put(rel, { line })
  os.date = function()
    return at
  end
  local made = backup.create(t.path(rel))
  os.date = real_date
  return made
end

-- a backup of an older version, which does not say which folder it is from, and a file of the user
vim.fn.writefile({ "old init" }, t.path("backups/20200101_000000_init.lua"))
vim.fn.writefile({ "own note" }, t.path("backups/note.txt"))

for i = 1, 8 do
  back_up("many/f" .. i, "M" .. i, "20260102_00000" .. i)
end
t.eq(
  "a batch of eight files: each has its backup",
  held("M"),
  { "M1", "M2", "M3", "M4", "M5", "M6", "M7", "M8" }
)

for i = 1, 7 do
  back_up("a/init.lua", "A" .. i, "20260103_00000" .. i)
end
t.eq("one file: the five newest are kept", held("A"), { "A3", "A4", "A5", "A6", "A7" })
t.eq("... the file of the same name in another folder keeps its own", held("B"), { "B" })
t.eq("... the other files keep theirs", #held("M"), 8)
t.eq("... a backup of an older version stays", held("old"), { "old init" })
t.eq("... and so does a file that is no backup", held("own"), { "own note" })

-- a name that looks like the numbered second backup of another
back_up("n/x", "X", "20260104_000000")
for i = 1, 6 do
  back_up("n/x_2", "Y" .. i, "20260104_000000")
end
t.eq("x_2 does not take the place of x", held("X"), { "X" })
t.eq("... and has its own five", held("Y"), { "Y2", "Y3", "Y4", "Y5", "Y6" })

for i = 10, 21 do
  back_up("fast", "F" .. i, "20260105_000000")
end
t.eq(
  "twelve backups in one second: the last five are kept",
  held("F"),
  { "F17", "F18", "F19", "F20", "F21" }
)

for i = 1, 5 do
  back_up("clock", "C" .. i, "20260106_00000" .. i)
end
local made = back_up("clock", "C6", "20250101_000000")
t.eq("the clock was set back: the new backup is there", vim.fn.filereadable(made or ""), 1)
t.eq("... in the place of the oldest other", held("C"), { "C2", "C3", "C4", "C5", "C6" })

local long = "long/" .. ("ü"):rep(120)
t.eq("a very long name is backed up", back_up(long, "L", "20260107_000000") ~= nil, true)

t.put("folder/inner", { "I" })
for _ = 1, 7 do
  backup.create(t.path("folder"))
end
local folders = vim.tbl_filter(function(file)
  return vim.fn.isdirectory(file) == 1
end, backup.list())
t.eq("a folder: five backups as well", #folders, 5)

t.finish("safety_backup_spec")
