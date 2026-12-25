-- TESTS/moved_buffers_spec.lua -- which open buffers go along with a rename or move in the tree, by each of the four
-- features that do one, and what happens when the installed lib.nvim is too old for it.
-- Windows leaves the link in the name of a buffer. Elsewhere Neovim resolves it, unless the link was not there yet when
-- the buffer got its name: so the buffers are made first and the link afterwards, and no name is made up here.
--
--   nvim --clean --headless -u NONE -l TESTS/moved_buffers_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
local api, uv = vim.api, vim.uv
vim.o.swapfile = false
vim.o.hidden = true
require("filetree.refs").setup({ enabled = false })

local typed
require("ui.kit").input = function(opts)
  opts.on_submit(typed)
end
local function feature(name)
  local mod = require("filetree.features.fileops." .. name)
  mod.setup({ enabled = true, confirm = false, use_safety = false }, t.adapter)
  return mod
end

---Each gives the entry `a/<old>` another name or place, the way its feature does it.
---@type table<string, fun(old: string): string>  what the entry is then
local ways = {
  smart_rename = function(old)
    t.at("a/" .. old)
    typed = "new"
    feature("smart_rename").rename_current()
    return "a/new"
  end,
  rename_batch = function(old)
    t.nodes = { t.node_of("a/" .. old) }
    feature("rename_batch").open()
    local buf = api.nvim_get_current_buf()
    api.nvim_buf_set_lines(buf, 2, -1, false, { "new" })
    vim.cmd("silent write")
    if api.nvim_buf_is_valid(buf) then api.nvim_buf_delete(buf, { force = true }) end
    return "a/new"
  end,
  move = function(old)
    t.at("a/" .. old)
    feature("move").move(t.path("dest"))
    return "dest/" .. old
  end,
  copy_move = function(old)
    local mod = feature("copy_move")
    t.at("a/" .. old)
    mod.stage_cut()
    t.at("dest")
    mod.paste()
    return "dest/" .. old
  end,
}

local function there(rel)
  return uv.fs_lstat(t.path(rel)) ~= nil
end
---Which entry the name of a buffer is, whatever leads to it.
local function entry(buf)
  return require("lib.nvim.fs.entry_key")(api.nvim_buf_get_name(buf))
end

---A buffer for each path, made before the link and loaded after it.
---@return integer[]?  nil when no link can be made here
local function open(rels, link, target)
  local bufs = {}
  for i, rel in ipairs(rels) do
    bufs[i] = vim.fn.bufadd(t.path(rel))
    vim.bo[bufs[i]].buflisted = true
  end
  if not uv.fs_symlink(t.path(target), t.path(link), { dir = true, junction = true }) then
    print("  n/a  this system lets this user make no link to a folder")
    return nil
  end
  for _, buf in ipairs(bufs) do
    local loaded, why = pcall(vim.fn.bufload, buf)
    if not loaded then
      -- Neovim 0.13 looks at the links again while it reads
      assert(tostring(why):find("E812", 1, true), why)
      print("  n/a  this Neovim loads no buffer that has a link in its name")
      return nil
    end
  end
  return bufs
end

local function fresh()
  vim.cmd("silent! %bwipeout!")
  uv.fs_unlink(t.path("link"))
  uv.fs_rmdir(t.path("link"))
  vim.fn.delete(t.path("a"), "rf")
  vim.fn.delete(t.path("dest"), "rf")
  vim.fn.mkdir(t.path("dest"), "p")
  t.put("a/f.md", { "disk" })
  t.put("a/dir/sub/x.md", { "deep" })
  t.said = {}
end

for _, way in ipairs({ "smart_rename", "rename_batch", "move", "copy_move" }) do
  local go = ways[way]

  -- the link leads below the folder that is renamed, so it is dead afterwards
  fresh()
  local bufs = open({ "link/x.md" }, "link", "a/dir/sub")
  if bufs then
    local now = go("dir")
    vim.wait(3000, function()
      return there(now) and not there("a/dir")
    end, 10)
    t.eq(
      way .. ": opened through a link below the folder",
      entry(bufs[1]),
      t.path(now .. "/sub/x.md")
    )
  end

  -- two buffers of one file: Neovim gives the new name to one of them only
  fresh()
  bufs = open({ "a/f.md", "link/f.md" }, "link", "a")
  if bufs and bufs[1] ~= bufs[2] then
    api.nvim_buf_set_lines(bufs[2], 0, -1, false, { "unsaved" })
    local now = go("f.md")
    vim.wait(3000, function()
      return there(now) and not there("a/f.md")
    end, 10)
    t.eq(way .. ": the buffer with unsaved changes has the new name", entry(bufs[2]), t.path(now))
    t.eq(
      "... and its text",
      { api.nvim_buf_get_lines(bufs[2], 0, -1, false)[1], vim.bo[bufs[2]].modified },
      { "unsaved", true }
    )
    t.eq(
      "... the other one has followed or is named",
      entry(bufs[1]) == t.path(now) or t.heard(("buffer %d keeps the old name"):format(bufs[1])),
      true
    )
  end

  -- a buffer of a plugin below the folder: its text is nowhere else
  fresh()
  local scratch = api.nvim_create_buf(true, false)
  api.nvim_buf_set_name(scratch, t.path("a/dir/sub/x.md"))
  vim.bo[scratch].buftype = "nofile"
  api.nvim_buf_set_lines(scratch, 0, -1, false, { "only here" })
  vim.bo[scratch].modified = false
  local now = go("dir")
  vim.wait(3000, function()
    return there(now) and not there("a/dir")
  end, 10)
  t.eq(way .. ": a buffer that is no file keeps its text", {
    entry(scratch),
    api.nvim_buf_get_lines(scratch, 0, -1, false),
  }, { t.path(now .. "/sub/x.md"), { "only here" } })

  -- a lib.nvim without the module: said, and nothing is touched
  fresh()
  local name = "lib.nvim.fs.moved_buffers"
  local kept = package.loaded[name]
  package.loaded[name] = nil
  package.preload[name] = function()
    error(("module '%s' not found:\n\tno field"):format(name), 0)
  end
  local ran, err = pcall(go, "f.md")
  vim.wait(3000, function()
    return t.heard("update lib.nvim")
  end, 10)
  package.preload[name], package.loaded[name] = nil, kept
  t.eq(way .. ", older lib.nvim: raises nothing", { ran, not ran and err or nil }, { true })
  t.eq("... says what is missing", t.heard("needs " .. name), true)
  t.eq("... and what to do", t.heard("update lib.nvim"), true)
  t.eq("... the file stays where it is", { t.cat("a/f.md"), t.ls("dest") }, { "disk", {} })
end

vim.cmd("silent! %bwipeout!")
t.finish("moved_buffers_spec")
