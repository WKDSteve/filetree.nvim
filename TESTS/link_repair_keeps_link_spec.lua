-- TESTS/link_repair_keeps_link_spec.lua -- a repair that cannot create the new link keeps the old one.
--
--   nvim --clean --headless -u NONE -l TESTS/link_repair_keeps_link_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
dofile(here .. "/fake_clipboard.lua")
local t = dofile(here .. "/fake_tree.lua")

-- the repair search answers with one candidate, and the list picks it
local candidate = t.path("new-target")
package.loaded["gopath.resolvers.common.tailsearch"] = {
  sanitize = function(p)
    return p
  end,
  cache_lookup = function()
    return { candidate }
  end,
}
package.loaded["filetree.util.select"] = function(items, _, cb)
  cb(items[1])
end

local link_create = require("filetree.features.fileops.link_create")
link_create.setup({ relative = "never" }, t.adapter)
local mutate = require("lib.nvim.cross.fs.mutate")
local uv = vim.uv

vim.fn.mkdir(candidate, "p")
vim.fn.mkdir(t.path("links"), "p")
local link = t.path("links/lnk")
-- a junction needs no privilege on Windows; elsewhere the flag is ignored
assert(uv.fs_symlink(t.path("gone"), link, { junction = true }))
local before = uv.fs_readlink(link)

-- Windows without Developer Mode: the new symlink cannot be made
local real_symlink = mutate.symlink
mutate.symlink = function()
  return false, "EPERM: operation not permitted"
end
link_create.repair(link)
mutate.symlink = real_symlink

t.eq("creating fails: the old link is still there", (uv.fs_lstat(link) or {}).type, "link")
t.eq("... pointing where it did", uv.fs_readlink(link), before)
t.eq("... nothing is left beside it", t.ls("links"), { "lnk" })
t.eq("... and the failure is said", t.heard("Failed to create symlink"), true)

mutate.symlink = function(target, path)
  return uv.fs_symlink(target, path, { junction = true })
end
link_create.repair(link)
mutate.symlink = real_symlink
t.eq(
  "creating works: the link leads to the candidate",
  uv.fs_realpath(link),
  uv.fs_realpath(candidate)
)
t.eq("... and the old one is gone", t.ls("links"), { "lnk" })

t.finish("link_repair_keeps_link_spec")
