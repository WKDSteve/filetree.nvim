-- TESTS/trash_nested_spec.lua -- a folder and a file in it, both marked and deleted at once.
--
--   nvim --clean --headless -u NONE -l TESTS/trash_nested_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
require("filetree.refs").setup({ enabled = false })
local platform = require("filetree.features.fileops.trash.platform")
local undo = require("filetree.features.fileops.trash.undo")
local trash = require("filetree.features.fileops.trash")

local sent
platform.available = function()
  return true
end
platform.send_batch = function(paths, cb)
  sent = paths
  cb(vim.tbl_map(function(p)
    assert(vim.uv.fs_rename(p, p .. ".in-bin")) -- moved, as a trash does it
    return { ok = true }
  end, paths))
end
trash.setup({ enabled = true, confirm = false }, t.adapter)

t.put("dir/sub/file", { "" })
t.put("dirty", { "" })
trash.delete_current({
  paths = { t.path("dir/sub/file"), t.path("dir"), t.path("dir/sub"), t.path("dirty") },
})
t.eq("only the folder and what is outside it are sent", sent, { t.path("dir"), t.path("dirty") })
t.eq("everything counts as deleted", t.heard("Moved 4/4 to trash"), true)
t.eq(
  "U has one entry for each thing that was sent",
  vim.tbl_map(function(e)
    return e.original_path
  end, undo.history()),
  { t.path("dirty"), t.path("dir") }
)

t.finish("trash_nested_spec")
