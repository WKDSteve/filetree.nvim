-- TESTS/marks_bulk_cap_spec.lua -- mark all, unmark all and invert take at most `max_visible_nodes` entries of the
-- tree; when they stop there it is said, or the next delete leaves the rest out without a word.
--
--   nvim --clean --headless -u NONE -l TESTS/marks_bulk_cap_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

require("filetree.config").get = function()
  return { max_visible_nodes = 3 }
end
local marks = require("filetree.features.org.marks")
marks.setup({ enabled = true, keymap = false }, t.adapter)

---Run `name` with `count` entries in the tree.
---@param name string
---@param count integer
---@return boolean said
local function run(name, count)
  t.nodes = {}
  for i = 1, count do
    t.nodes[i] = { path = t.path("f" .. i), name = "f" .. i, type = "file", line_number = i }
  end
  t.said = {}
  marks[name]()
  return t.heard("stopped after 3 entries")
end
for _, name in ipairs({ "mark_all_visible", "unmark_all_visible", "invert_visible" }) do
  t.eq(name .. ": all of them, nothing to say", run(name, 2), false)
  t.eq(name .. ": as many as are taken at most", run(name, 3), true)
end

t.finish("marks_bulk_cap_spec")
