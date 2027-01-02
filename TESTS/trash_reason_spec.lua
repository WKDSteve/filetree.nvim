-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, duplicate-set-field
-- TESTS/trash_reason_spec.lua -- when the trash program of Linux refuses one item, what it says is passed on. The
-- program is a stand-in, nothing is trashed.
--
--   nvim --clean --headless -u NONE -l TESTS/trash_reason_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

local script, tool
local real_system, real_executable = vim.system, vim.fn.executable
vim.system = function(cmd, opts, on_exit)
  if vim.fs.basename(cmd[1]) == tool then cmd = { "sh", "-c", script } end
  return real_system(cmd, opts, on_exit)
end
vim.fn.executable = function(name)
  if name == "gio" or name == "trash-put" then return name == tool and 1 or 0 end
  return real_executable(name)
end
if vim.fn.has("win32") == 1 or vim.fn.has("mac") == 1 then
  print("  skip the trash programs of Linux")
  t.finish("trash_reason_spec")
end

t.put("a", { "A" })
---@return string?
local function refusal(name, text)
  tool, script = name, text
  local got
  require("filetree.features.fileops.trash.platform").send(t.path("a"), function(result)
    got = result
  end)
  vim.wait(10000, function()
    return got ~= nil
  end, 5)
  return got.err
end
t.eq(
  "gio: its first line",
  refusal("gio", "echo 'gio: a: no permission' >&2; echo more >&2; exit 1"),
  "gio trash failed: gio: a: no permission"
)
t.eq(
  "trash-put",
  refusal("trash-put", "echo 'cannot trash' >&2; exit 74"),
  "trash-put failed: cannot trash"
)
t.eq("one that says nothing", refusal("gio", "exit 1"), "gio trash failed")

t.finish("trash_reason_spec")
