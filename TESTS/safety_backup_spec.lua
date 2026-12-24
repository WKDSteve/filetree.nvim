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
t.eq(
  "two files of one name in one second: both are kept",
  vim.tbl_map(function(file)
    return vim.fn.readfile(file)[1]
  end, backup.list()),
  { "A", "B" }
)

t.finish("safety_backup_spec")
