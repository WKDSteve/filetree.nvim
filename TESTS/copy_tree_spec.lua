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

if vim.fn.has("win32") == 0 then
  -- ── what cannot be read is no copy ──────────────────────────────────────────

  if vim.uv.getuid() ~= 0 then
    t.put("locked/x", { "X" })
    t.put("holds/a", { "A" })
    t.put("holds/locked/x", { "X" })
    for _, rel in ipairs({ "locked", "holds/locked" }) do
      assert(vim.uv.fs_chmod(t.path(rel), 0))
    end
    ran, ok, err = pcall(copy_tree.copy, t.path("locked"), t.path("locked2"))
    t.eq("a folder that may not be listed is no empty folder", { ran, ok }, { true, false })
    t.eq("... the reason says so", tostring(err):match("^%u+"), "EACCES")
    t.eq("... and nothing is left behind", vim.uv.fs_stat(t.path("locked2")), nil)
    ran, ok = pcall(copy_tree.copy, t.path("holds"), t.path("holds2"))
    t.eq("... nor is one further down", { ran, ok }, { true, false })
    for _, rel in ipairs({ "locked", "holds/locked" }) do
      assert(vim.uv.fs_chmod(t.path(rel), 448))
    end
  end

  -- ── the rights of a folder ──────────────────────────────────────────────────

  local function mode(rel)
    return ("%o"):format(assert(vim.uv.fs_stat(t.path(rel))).mode % 512)
  end
  t.put("private/inner/x", { "X" })
  assert(vim.uv.fs_chmod(t.path("private/inner"), tonumber("500", 8)))
  assert(vim.uv.fs_chmod(t.path("private"), tonumber("700", 8)))
  ran, ok = pcall(copy_tree.copy, t.path("private"), t.path("private2"))
  t.eq("a private folder is copied", { ran, ok, files("private2") }, { true, true, { "inner/x" } })
  t.eq("... and stays private", mode("private2"), "700")
  t.eq("... a read-only one in it as well", mode("private2/inner"), "500")
  for _, rel in ipairs({ "private/inner", "private2/inner" }) do
    vim.uv.fs_chmod(t.path(rel), 448)
  end

  -- ── a named pipe ────────────────────────────────────────────────────────────

  vim.fn.mkdir(t.path("pipes"), "p")
  if vim.fn.executable("mkfifo") == 1 then
    vim.fn.system({ "mkfifo", t.path("pipes/p") })
    -- reading it would hold this process for good: a child that is ended after a while tries it
    local lua = ("lua io.stdout:write(tostring(select(2, require('filetree.util.copy_tree').copy(%q, %q))))"):format(
      t.path("pipes"),
      t.path("pipes2")
    )
    local argv = { vim.v.progpath, "--clean", "--headless", "--cmd" }
    argv[#argv + 1] = "set rtp^="
      .. vim.fn.escape(table.concat(vim.api.nvim_list_runtime_paths(), ","), " ")
    vim.list_extend(argv, { "-c", lua, "-c", "qa!" })
    local res = vim.system(argv, { timeout = 10000, text = true }):wait()
    t.eq("a named pipe does not hold the copy", res.signal, 0)
    t.eq("... it is refused", (res.stdout or ""):match("no regular file"), "no regular file")
  end
end

t.finish("copy_tree_spec")
