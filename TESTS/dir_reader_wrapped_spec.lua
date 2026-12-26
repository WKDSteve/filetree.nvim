---@diagnostic disable: duplicate-set-field
-- TESTS/dir_reader_wrapped_spec.lua -- the threads of `util.dir_reader` answer although its module functions have
-- been wrapped (runtime-analysis' telemetry wraps every function of a module to count its calls). A thread gets
-- the function as bytecode, which carries no upvalues: the wrapper would have nothing to call there.
--
--   nvim --clean --headless -u NONE -l TESTS/dir_reader_wrapped_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

local reader = require("filetree.util.dir_reader")
local calls = 0
for name, fn in pairs(reader) do
  if type(fn) == "function" then
    reader[name] = function(...)
      calls = calls + 1
      return fn(...)
    end
  end
end

t.put("a.txt", { "a" })

for _, shared in ipairs({ reader._shared, true }) do
  reader._shared = shared
  local way = shared and "shared memory" or "pipe"
  local entries
  reader.scandir(t.work, function(_, got)
    entries = got
  end)
  vim.wait(5000, function()
    return entries ~= nil
  end, 1)
  t.eq(way .. ": a wrapped reader lists a folder", entries, { { name = "a.txt", type = "file" } })
end

t.eq("... and says which paths answer", reader.answers({ t.work }, 5000), { [t.work] = true })
t.eq("the wrappers were the ones called", calls > 0, true)

t.finish("dir_reader_wrapped_spec")
