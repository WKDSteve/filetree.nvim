-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil
-- TESTS/top_level_fixture.lua -- shared by the two specs of the top-level `keymaps` and `autocmds` tables:
-- setup() on the own tree, and on the neo-tree adapter with a stand-in for neo-tree (a `neo-tree` module
-- that exists, and a buffer with its filetype: what the features bind goes the same way as with the real
-- one). Not a spec itself; loaded with `dofile`.

-- never the Neovim folders of the person, also when started directly (TESTS/own_dirs.lua)
dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/own_dirs.lua")

local here = vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, "S").source:sub(2)))
local t = dofile(here .. "/fake_tree.lua")

local F = { t = t }

---@param name string
---@param ok any
---@param detail any
function t.check(name, ok, detail)
  t.eq(name, ok and true or detail or false, true)
end

t.put("a.txt", { "a" })
vim.fn.chdir(t.work)
vim.cmd("edit " .. vim.fn.fnameescape(t.path("a.txt")))

package.preload["neo-tree"] = function()
  return { config = {}, ensure_config = function() end }
end

local filetree = require("filetree")
F.filetree = filetree

---@param opts table
function F.setup(opts)
  filetree.setup(vim.tbl_extend("keep", opts, { adapter = "native", deps_popup = false }))
  F.settle()
end

function F.settle()
  vim.wait(120, function()
    return false
  end)
end

---Open the tree of `backend` ("native" or "neotree") and return its buffer.
---@param backend string
---@return integer
function F.tree(backend)
  if backend == "native" then
    filetree.adapter().open_cwd()
    F.settle()
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.bo[buf].filetype:find("filetree", 1, true) and #vim.fn.win_findbuf(buf) > 0 then
        return buf
      end
    end
    error("the own tree did not open")
  end
  vim.cmd("topleft vnew")
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].buftype = "nofile"
  vim.b[buf].neo_tree_source = "filesystem"
  vim.bo[buf].filetype = "neo-tree"
  F.settle()
  return buf
end

---@param buf integer|nil  nil: the global mappings
---@param lhs string
---@return string  the desc of the normal-mode mapping on `lhs`, "" when there is none
function F.desc(buf, lhs)
  local function read()
    local m = vim.fn.maparg(lhs, "n", false, true)
    if type(m) ~= "table" or not m.lhs then return "" end
    if (buf ~= nil) ~= (m.buffer == 1) then return "" end
    return m.desc or ""
  end
  if buf then return vim.api.nvim_buf_call(buf, read) end
  return read()
end

---Does a mapping on `lhs` belong to filetree's `what` (a part of its desc)? On the own tree a key
---that other actions claim too runs through the tree's dispatcher, which writes "[filetree] ".
---@param buf integer|nil
---@param lhs string
---@param what string
function F.has(buf, lhs, what)
  return F.desc(buf, lhs):lower():find(what:lower(), 1, true) ~= nil
end

return F
