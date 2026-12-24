-- TESTS/line_break_name_spec.lua -- a file name with a line break does not keep a list from opening.
--
--   nvim --clean --headless -u NONE -l TESTS/line_break_name_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
if vim.fn.has("win32") == 1 then
  print("n/a  no such names on Windows")
  t.finish("line_break_name_spec")
  return
end

t.put("two\nlines", { "x" })
local bad = t.path("two\nlines")

---The error of `fn`, or whether a window on screen has a line with `two?lines` in it.
local function shown(fn)
  local ok, err = pcall(fn)
  if not ok then return err end
  local found = false
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
    if table.concat(lines, "\n"):find("two?lines", 1, true) then
      found = true
      vim.api.nvim_win_close(win, true)
    end
  end
  return found
end

t.at("two\nlines")
local marks = require("filetree.features.org.marks")
marks.setup({ enabled = true }, t.adapter)
marks.toggle(bad)
t.eq("the marked nodes", shown(marks.show), true)

local undo = require("filetree.features.fileops.trash.undo")
undo.record(bad, {})
t.eq("the trash history", shown(undo.show_history), true)

local node_info = require("filetree.features.ui.node_info")
node_info.setup({ keymap = false, references = false }, t.adapter)
t.eq("the node info", shown(node_info.show_current), true)

assert(vim.uv.fs_symlink(bad, t.path("link")))
t.at("link")
local link_create = require("filetree.features.fileops.link_create")
marks.clear_all()
marks.toggle(t.path("link"))
link_create.setup({ enabled = true }, t.adapter)
t.eq("the symlink check", shown(link_create.check_all), true)

t.finish("line_break_name_spec")
