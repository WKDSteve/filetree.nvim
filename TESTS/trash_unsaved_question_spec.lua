-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil
-- TESTS/trash_unsaved_question_spec.lua -- a delete closes the open buffers of the file, and `U` brings the file back
-- as it was saved last: the question names unsaved changes before they are lost. Nothing is deleted here.
--
--   nvim --clean --headless -u NONE -l TESTS/trash_unsaved_question_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

local asked
package.loaded["filetree.util.confirm"] = function(opts)
  asked = opts.question
  opts.on_choice(false)
end
package.loaded["filetree.util.confirm_choice"] = function(question, _, cb)
  asked = question
  cb("Cancel")
end
local trash = require("filetree.features.fileops.trash")
trash.setup({ enabled = true, keymap = false }, t.adapter)

---@param ... string
---@return string? question
local function question(...)
  asked = nil
  trash.delete_current({ paths = vim.tbl_map(t.path, { ... }) })
  vim.wait(8000, function()
    return asked ~= nil
  end, 5)
  return asked
end
---@param text string?
---@return string? note
local function note(text)
  return text and text:lower():match("unsaved changes in [%w ]+ are lost")
end
local function edit(rel)
  vim.cmd.edit({ args = { vim.fn.fnameescape(t.path(rel)) }, bang = true })
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "typed" })
end

vim.o.hidden = true
t.put("p/d/one.txt", { "1" })
t.put("p/d/two.txt", { "2" })
t.put("p/d2/three.txt", { "3" })

local q = question("p/d/one.txt")
t.eq("a question comes", q ~= nil, true)
t.eq("nothing open: no note", note(q), nil)
edit("p/d/one.txt")
local one = "unsaved changes in an open buffer are lost"
t.eq("a file with unsaved changes", note(question("p/d/one.txt")), one)
t.eq("the folder above it", note(question("p/d")), one)
t.eq("another folder whose name begins the same", note(question("p/d2")), nil)
t.eq("several items", note(question("p/d/one.txt", "p/d2")), one)
t.eq("several others", note(question("p/d/two.txt", "p/d2")), nil)
edit("p/d/two.txt")
local two = "unsaved changes in 2 open buffers are lost"
t.eq("two files in the folder", note(question("p/d")), two)
t.eq("a folder and a file in it: each buffer once", note(question("p/d", "p/d/one.txt")), two)

local real = vim.fn.confirm
---@diagnostic disable-next-line: duplicate-set-field
vim.fn.confirm = function(text)
  asked = text
  return 2
end
trash.delete(t.path("p/d/one.txt"))
vim.fn.confirm = real
t.eq("the question of the API", note(asked), one)
t.eq("nothing was deleted", t.cat("p/d/one.txt"), "1")

t.finish("trash_unsaved_question_spec")
