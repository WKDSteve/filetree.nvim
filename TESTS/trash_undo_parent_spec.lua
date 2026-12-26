-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, duplicate-set-field
-- TESTS/trash_undo_parent_spec.lua -- `U` when the folder the item was in is gone: it is made again and said
-- so. Not when a part of the way is a file now, or a symbolic link that was not there at the delete: then
-- nothing is touched. The trash is a temporary XDG_DATA_HOME and the restore is one rename.
--
--   nvim --clean --headless -u NONE -l TESTS/trash_undo_parent_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

vim.env.XDG_DATA_HOME = t.path("data")
local real_executable = vim.fn.executable
vim.fn.executable = function(name)
  if name == "gio" then return 0 end
  return real_executable(name)
end
local asked = 0
package.loaded["filetree.util.confirm_choice"] = function(_, _, cb)
  asked = asked + 1
  cb("Yes")
end
package.loaded["filetree.util.confirm"] = function(o)
  asked = asked + 1
  o.on_choice(true)
end
vim.api.nvim_list_uis = function()
  return { {} }
end

local uv = vim.uv
local undo = require("filetree.features.fileops.trash.undo")
local xdg = require("filetree.features.fileops.trash.xdg")

local items = {} ---@type table<string, table>

---`rel` with its own name as content goes to the trash.
local function trash(rel, tag)
  t.put(rel, { rel })
  local before = undo.before(t.path(rel))
  local item = assert(xdg.reserve(t.path(rel)))
  assert(uv.fs_rename(t.path(rel), item.file))
  undo.record(t.path(rel), before, tag)
  undo.last().platform = "linux"
  items[rel] = item
end
local function write_item(file)
  local fd = assert(uv.fs_open(file, "w", 420))
  assert(uv.fs_close(fd))
end
---Press `U`: whether something came back.
local function press()
  t.said, asked = {}, 0
  local ok
  undo.restore_last(function(o)
    ok = o
  end)
  vim.wait(5000, function()
    return not undo.busy()
  end, 5)
  return ok
end
local function gone(rel)
  assert(vim.fn.delete(t.path(rel), "rf") == 0)
end
local function there(rel)
  return uv.fs_lstat(t.path(rel)) ~= nil
end
---Whatever is left of the last press goes off the history: the next case starts with an empty one.
local function clear()
  require("filetree.config").get = function()
    return { features = { trash = { max_history = 1 } } }
  end
  trash("clear/one")
  press()
  require("filetree.config").get = function()
    return { features = { trash = { max_history = 50 } } }
  end
end

trash("src/gone/sub/f")
gone("src/gone")
t.eq("the folders are gone: they are made and the file is back", press(), true)
t.eq("... with its content", t.cat("src/gone/sub/f"), "src/gone/sub/f")
t.eq("... and it is said", t.heard("sub was gone and was made again"), true)

trash("nofile/sub/f")
gone("nofile")
assert(uv.fs_rename(items["nofile/sub/f"].file, items["nofile/sub/f"].file .. ".away"))
t.eq(
  "nothing in the trash: no folder is left behind",
  { press(), there("nofile") },
  { false, false }
)
clear()

local group = undo.new_group()
trash("grp/sub/doc", { group = group, role = "primary" })
trash("grp/sub/asset", { group = group, role = "asset" })
gone("grp")
t.eq("items deleted together", { press(), t.cat("grp/sub/asset") }, { true, "grp/sub/asset" })
t.eq("... the folder is named", t.heard("Gone and made again:"), true)

trash("isfile/sub/f")
gone("isfile")
t.put("isfile", { "NOW A FILE" })
t.eq("a part of the way is a file now: refused", press(), false)
t.eq("... it is said", t.heard("isfile is a file now"), true)
t.eq("... the file is as it was", t.cat("isfile"), "NOW A FILE")
t.eq("... and the item is still in the trash", uv.fs_lstat(items["isfile/sub/f"].file) ~= nil, true)
clear()

---`rel` becomes a link to the folder `to`.
local function link(to, rel)
  return uv.fs_symlink(t.path(to), t.path(rel), { dir = true })
end
t.put("probe/x", { "" })
if not link("probe", "probe.link") then
  print("n/a  this system makes no symbolic link for us")
  t.finish("trash_undo_parent_spec")
  return
end

trash("linked/dir/f")
gone("linked/dir")
t.put("other/f", { "OTHER" })
assert(link("other", "linked/dir"))
t.eq("the folder is a link now, a file of that name behind it: refused", press(), false)
t.eq("... without asking whether to replace it", asked, 0)
t.eq("... what is behind the link is untouched", { t.ls("other"), t.cat("other/f") }, {
  { "f" },
  "OTHER",
})
t.eq("... it is said", t.heard("not the same as at the delete"), true)
clear()

trash("above/a/b/f")
gone("above/a")
vim.fn.mkdir(t.path("elsewhere"), "p")
assert(link("elsewhere", "above/a"))
t.eq("a link higher up, the folder below gone: refused", press(), false)
t.eq("... nothing is made behind the link", t.ls("elsewhere"), {})
clear()

trash("dangling/a/f")
gone("dangling/a")
assert(link("nowhere", "dangling/a"))
t.eq("a link that leads nowhere: refused", { press(), there("nowhere") }, { false, false })
clear()

-- the folder was reached through a link, and the link is gone: nothing is made in its old place
t.put("target/sub/keep", { "" })
assert(link("target", "gonelink"))
trash("gonelink/sub/f")
assert(uv.fs_unlink(t.path("gonelink")))
t.eq(
  "a link that was on the way is gone: refused",
  { press(), there("gonelink") },
  { false, false }
)
t.eq("... said with both folders", {
  t.heard("not the same as at the delete"),
  t.heard("was " .. t.path("target/sub") .. " then"),
  t.heard("would be " .. t.path("gonelink/sub") .. " now"),
  t.heard("The item stays in the trash"),
}, { true, true, true, true })
t.eq("... as it does", uv.fs_lstat(items["gonelink/sub/f"].file) ~= nil, true)
clear()

-- an item directly in the root: nothing is written there, the rename is only noted
do
  local root = t.work:match("^%a:/") or "/"
  local path = root .. "filetree-spec-root-item"
  local item = assert(xdg.reserve(path))
  write_item(item.file)
  trash("rootcase/older")
  t.eq("an older delete and one directly in the root", uv.fs_lstat(path), nil)
  local older = undo.history()[1].original_path
  -- the item is in the trash already: what `d` notes of it is taken from there
  local before, there_now = undo.before(path), undo.before(item.file)
  for _, key in ipairs({ "dev", "ino", "kind", "size", "mtime" }) do
    before[key] = there_now[key]
  end
  undo.record(path, before)
  undo.last().platform = "linux"
  local rename, moved = uv.fs_rename, {}
  uv.fs_rename = function(from, to)
    moved[#moved + 1] = to
    if to == path then return true end
    return rename(from, to)
  end
  local ok = press()
  uv.fs_rename = rename
  t.eq("... it comes back, not the older one", { ok, moved }, { true, { path } })
  t.eq("... which stays", undo.history()[1].original_path, older)
  clear()
end

t.put("real/keep", { "" })
assert(link("real", "was"))
trash("was/sub/f")
gone("real/sub")
t.eq("a link that was on the way already: made and restored through it", press(), true)
t.eq("... where the file was", t.cat("real/sub/f"), "was/sub/f")

t.finish("trash_undo_parent_spec")
