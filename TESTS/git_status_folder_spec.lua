-- TESTS/git_status_folder_spec.lua -- an untracked folder has its badge on every tree plugin.
--
--   nvim --clean --headless -u NONE -l TESTS/git_status_folder_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
vim.fn.mkdir(t.path(".git"), "p")
vim.cmd.cd(vim.fn.fnameescape(t.work))
require("filetree.util.git_status").status = function(_, _, cb)
  vim.schedule(function()
    cb({ ["new/"] = { code = "??" }, ["changed"] = { code = " M" } })
  end)
  return { stop = function() end }
end
local buf = vim.api.nvim_create_buf(false, true)
local names = { "new", "changed", "clean" }
vim.api.nvim_buf_set_lines(buf, 0, -1, false, names)
local git_status = require("filetree.features.git.git_status")
git_status.setup(
  { enabled = true, keymap_prev_modified = false, keymap_next_modified = false },
  vim.tbl_extend("force", t.adapter, {
    get_bufnr = function()
      return buf
    end,
    get_node_at_line = function(_, line)
      return { path = t.path(names[line + 1]) }
    end,
  })
)
local function badges()
  return vim.tbl_map(function(mark)
    return names[mark[2] + 1] .. mark[4].virt_text[1][1]
  end, vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true }))
end
vim.wait(1000, function()
  return #badges() > 0
end, 5)
t.eq("the untracked folder and the changed file", badges(), { "new ?", "changed ●" })
git_status.teardown()

vim.cmd.cd("/")
t.finish("git_status_folder_spec")
