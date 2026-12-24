-- TESTS/copy_tree_spec.lua -- copying a folder (`filetree.util.copy_tree`): into itself, and where it may not.
--
--   nvim --clean --headless -u NONE -l TESTS/copy_tree_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
local copy_tree = require("filetree.util.copy_tree")

---Every file below `rel`, relative to it.
local function files(rel)
  local out = {}
  for name, kind in vim.fs.dir(t.path(rel), { depth = 20 }) do
    if kind == "file" then out[#out + 1] = name end
  end
  table.sort(out)
  return out
end

t.put("d/x", { "X" })
t.put("d/sub/y", { "Y" })
local ran, ok = pcall(copy_tree.copy, t.path("d"), t.path("d/d"))
t.eq("a folder copied into itself: done", ran and ok, true)
t.eq("... once, not down to the longest path", files("d"), { "d/sub/y", "d/x", "sub/y", "x" })

-- a copy that finds itself again doubles in every round below: do not start that one
if #files("d") ~= 4 then t.finish("copy_tree_spec") end

t.put("e/x", { "X" })
t.put("e/sub/y", { "Y" })
ran, ok = pcall(copy_tree.copy, t.path("e"), t.path("e/sub/e"))
t.eq("into a folder further down: done", ran and ok, true)
t.eq("... once as well", files("e"), { "sub/e/sub/y", "sub/e/x", "sub/y", "x" })

-- NTFS file ids do not fit a Lua number: two folders may show the same one
t.put("ids/one/x", { "1" })
t.put("ids/two/x", { "2" })
local stats = { fs_stat = vim.uv.fs_stat, fs_lstat = vim.uv.fs_lstat }
for name, real in pairs(stats) do
  vim.uv[name] = function(path)
    local stat = real(path)
    if stat then stat.ino = 2 ^ 60 end
    return stat
  end
end
ran, ok = pcall(copy_tree.copy, t.path("ids"), t.path("ids2"))
for name, real in pairs(stats) do
  vim.uv[name] = real
end
t.eq("folders that show one inode number: done", ran and ok, true)
t.eq("... and none is left out", files("ids2"), { "one/x", "two/x" })

-- a file where the folder has to go: mkdir raises
t.put("in/the/way", { "" })
local err
ran, ok, err = pcall(copy_tree.copy, t.path("d"), t.path("in/the/way/d"))
t.eq("a folder that cannot be made is a failure, not an error", { ran, ok }, { true, false })
t.eq("... with a reason", type(err), "string")

t.finish("copy_tree_spec")
