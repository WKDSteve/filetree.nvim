-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil
-- TESTS/traverse_up_cursor_spec.lua -- `-` of `tree_traverse` leaves the cursor on the folder one comes from, as the
-- `-` of the own tree does, and a count does for each step.
--
--   nvim --clean --headless -u NONE -l TESTS/traverse_up_cursor_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local T = dofile(here .. "/native_drive.lua")({
  name = "traverse_up_cursor_spec",
  setup = { native = { watch = false } },
  features = {
    file_watcher = { enabled = false },
    tree_traverse = { enabled = true },
  },
  files = { "a/x.txt", "m/b/x.txt", "m/c/y.txt", "m/c/deep/x.txt", "z/x.txt" },
})
local adapter = T.adapter

---@return string? name  The entry under the cursor.
local function on()
  local node = adapter.get_current_node()
  return node and node.name
end
---@param rel string
---@param keys string
local function press(rel, keys)
  adapter.set_root(T.dir .. "/" .. rel)
  T.settle(80)
  T.feed(keys)
  T.settle(80)
end

press("m/c", "-")
T.eq("the parent is the root", vim.fs.basename(adapter.get_root_path()), "m")
T.eq("the cursor is on the folder one comes from", on(), "c")
press("m/c/deep", "2-")
T.eq("two steps up", vim.fs.basename(adapter.get_root_path()), "m")
T.eq("... on the folder that leads back", on(), "c")

-- A backend that draws later (neo-tree): until then the folder is the root, in line 1 of the old tree.
local win = vim.api.nvim_get_current_win()
local lines = { ["/p/c"] = 1, ["/p/c/x"] = 2 }
local placed = {}
local traverse = require("filetree.features.nav.tree_traverse")
traverse.setup({ enabled = true }, {
  name = "late",
  is_open = function()
    return true, vim.api.nvim_get_current_buf()
  end,
  get_winid = function()
    return win
  end,
  get_root_path = function()
    return "/p/c"
  end,
  set_root = function()
    vim.defer_fn(function()
      lines = { ["/p"] = 1, ["/p/a"] = 2, ["/p/c"] = 3 }
    end, 100)
    return true
  end,
  get_node_line = function(path)
    return lines[path]
  end,
  scroll_to_line = function(line)
    placed[#placed + 1] = line
    return true
  end,
})
traverse.up()
vim.wait(1500, function()
  return placed[1] ~= nil
end, 10)
T.eq("a tree that is drawn later: the line in the new one", placed, { 3 })

T.finish()
