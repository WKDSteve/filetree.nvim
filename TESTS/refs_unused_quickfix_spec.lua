-- TESTS/refs_unused_quickfix_spec.lua -- `:Filetree refs unused <dir>` in the quickfix list: what is left in it when
-- `:Filetree mdrefs confirm` comes is what goes to the trash (a stand-in).
--
--   nvim --clean --headless -u NONE -l TESTS/refs_unused_quickfix_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

local refs_picker = require("filetree.util.refs_picker")
local report = require("filetree.refs.report")
require("filetree.refs").setup({ providers = { markdown = true }, picker = "quickfix" })

local trashed
report.delete_paths = function(paths)
  trashed = paths
end

---What goes to the trash when only the rows `keep` says yes to are left in the list.
---@param dir string
---@param keep fun(row: table): boolean
---@return string[]?
local function confirmed(dir, keep)
  trashed = nil
  vim.fn.setqflist({}, "f")
  report.unused(dir)
  vim.wait(20000, function()
    return #vim.fn.getqflist() > 0
  end, 5)
  vim.fn.setqflist(vim.tbl_filter(keep, vim.fn.getqflist()), "r")
  refs_picker.qf_confirm()
  vim.wait(20000, function()
    return trashed ~= nil
  end, 5)
  return trashed
end

vim.fn.mkdir(t.path(".git"), "p")
t.put("assets/a.png", { "a" })
t.put("assets/b.png", { "b" })
local function first(row)
  return row.text:find("a.png", 1, true) ~= nil
end
t.eq("a folder is given", confirmed(t.path("assets"), first), { t.path("assets/a.png") })
t.eq("with a slash at its end", confirmed(t.path("assets/"), first), { t.path("assets/a.png") })

-- two names of one file: they share a buffer, and that has only one of the names
assert(vim.uv.fs_link(t.path("assets/a.png"), t.path("assets/c.png")))
local pair = { t.path("assets/a.png"), t.path("assets/c.png") }
for _, name in ipairs({ "a.png", "c.png" }) do
  t.eq(
    "of two names of one file it is the one that is left: " .. name,
    confirmed(t.path("assets"), function(row)
      return row.text:find(name, 1, true) ~= nil
    end),
    { t.path("assets/" .. name) }
  )
end
t.eq(
  "and both when both are left",
  confirmed(t.path("assets"), function(row)
    return row.text:find("b.png", 1, true) == nil
  end),
  pair
)

vim.cmd.cd("/")
t.finish("refs_unused_quickfix_spec")
