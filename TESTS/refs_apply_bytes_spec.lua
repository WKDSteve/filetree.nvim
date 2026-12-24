-- TESTS/refs_apply_bytes_spec.lua -- rewriting a reference changes the reference and no other byte.
--
--   nvim --clean --headless -u NONE -l TESTS/refs_apply_bytes_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
local apply = require("filetree.refs.apply")

local function write(rel, bytes)
  local f = assert(io.open(t.path(rel), "wb"))
  f:write(bytes)
  f:close()
end
local function read(rel)
  local f = assert(io.open(t.path(rel), "rb"))
  local bytes = f:read("*a")
  f:close()
  return bytes
end
local function ref(rel, line, col)
  return { file = t.path(rel), line = line, col = col, target = "old", new_target = "newer" }
end

for name, case in pairs({
  ["CRLF, a byte order mark"] = {
    "\239\187\191see old\r\nx\r\nold\r\n",
    5,
    "\239\187\191see newer\r\nx\r\nnewer\r\n",
  },
  ["no line break at the end"] = { "see old\nx\nold", 5, "see newer\nx\nnewer" },
  ["mixed line ends, a NUL"] = { "see old\r\nx\0y\nold\n", 5, "see newer\r\nx\0y\nnewer\n" },
}) do
  write("f.md", case[1])
  local applied = apply.run({ ref("f.md", 1, case[2]), ref("f.md", 3, 1) }, {})
  t.eq(name .. ": both rewritten", applied, 2)
  t.eq(name .. ": every other byte is kept", read("f.md"), case[3])
  apply.undo()
  t.eq(name .. ": undone to the byte", read("f.md"), case[1])
end

-- a file that cannot be written is not counted as done
if vim.fn.has("win32") == 0 and vim.uv.getuid() ~= 0 then
  vim.fn.mkdir(t.path("ro"))
  write("ro/f.md", "old\n")
  assert(vim.uv.fs_chmod(t.path("ro/f.md"), 256)) -- 0400
  local applied, files, id = apply.run({ ref("ro/f.md", 1, 1) }, {})
  t.eq("a file that cannot be written: nothing done", { applied, files, id }, { 0, 0 })
  t.eq("... and it is said", t.heard("Could not update"), true)
  t.eq("... and the file is as it was", read("ro/f.md"), "old\n")
end

t.finish("refs_apply_bytes_spec")
