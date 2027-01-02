-- TESTS/telescope_selection_spec.lua -- a key before the Telescope list is there: nothing is selected yet.
-- telescope's get_selected_entry() is one global for all pickers and still names the entry of the last one: the picker
-- of `:Filetree refs unused` handed a file of the last list to the trash.
--
--   nvim --clean --headless -u NONE -l TESTS/telescope_selection_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

local selected ---@type table|nil what is selected in this picker
local typed = ""
local press_enter, find_enter
local closed = 0
local last = { value = { file = "/last/picker.png" }, path = "/last/picker.png" }
local picker = {
  get_multi_selection = function()
    return {}
  end,
  get_selection = function()
    return selected
  end,
  _get_prompt = function()
    return typed
  end,
}
for name, mod in pairs({
  ["telescope"] = {},
  ["telescope.pickers"] = {
    new = function(_, opts)
      return {
        find = function()
          opts.attach_mappings(1, function() end)
        end,
      }
    end,
  },
  ["telescope.finders"] = { new_table = function() end },
  ["telescope.config"] = {
    values = { generic_sorter = function() end, grep_previewer = function() end },
  },
  ["telescope.actions"] = {
    close = function()
      closed = closed + 1
    end,
    select_default = {
      replace = function(_, fn)
        press_enter = fn
      end,
    },
  },
  ["telescope.actions.state"] = {
    get_selected_entry = function()
      return last
    end,
    get_current_picker = function()
      return picker
    end,
  },
  ["telescope.builtin"] = {
    find_files = function(opts)
      opts.attach_mappings(1, function(_, _, fn)
        find_enter = fn
      end)
    end,
  },
}) do
  package.loaded[name] = mod
end

-- the picker of references and unused files
local confirmed = {}
require("filetree.util.refs_picker").pick(
  { { file = "/this/one.png", line = 1, display = "one.png" } },
  { prefer = "telescope" },
  function(chosen)
    confirmed[#confirmed + 1] = chosen
  end,
  function() end
)
press_enter()
t.eq("refs picker: an early <CR> confirms nothing", #confirmed, 0)
t.eq("refs picker: and the picker stays", closed, 0)
typed = "zzz"
press_enter()
t.eq("refs picker: a filter that matches nothing confirms none of them", confirmed[1], {})
typed, selected = "", { value = { file = "/this/one.png" } }
press_enter()
t.eq("refs picker: with the list there it is the selected one", confirmed[2], { selected.value })

-- find files: opens the file it was given
vim.fn.writefile({ "x" }, t.path("mine.txt"))
vim.fn.writefile({ "x" }, t.path("other.txt"))
selected = nil
local ff = require("filetree.features.search.find_files")
ff.setup({ enabled = true, keymap = false }, t.adapter)
ff.find_telescope(t.work)
last = { path = t.path("other.txt") }
vim.cmd("enew")
find_enter(1)
vim.wait(50)
t.eq("find files: an early <CR> does not open the last picker's file", vim.fn.bufname(), "")
selected = { path = t.path("mine.txt") }
find_enter(1)
vim.wait(1000, function()
  return vim.fn.bufname() ~= ""
end, 5)
t.eq(
  "find files: with the list there it is the selected one",
  vim.fs.basename(vim.fn.bufname()),
  "mine.txt"
)

-- the window a live grep or a list of references started in the tree opens its file in
local target = require("filetree.util.window").telescope_target
vim.cmd("silent! only | enew")
local editor = vim.api.nvim_get_current_win()
t.eq("target: a picker from an editor window keeps it", target({ original_win_id = editor }), 0)
vim.cmd("topleft vnew")
local tree = vim.api.nvim_get_current_win()
vim.bo.buftype, vim.bo.filetype = "nofile", "neo-tree"
vim.wo.winfixbuf = true
t.eq("target: one from the tree gets the editor window", target({ original_win_id = tree }), editor)
vim.api.nvim_win_close(editor, true)
local new = target({ original_win_id = tree })
t.eq("target: with the tree alone a window is opened", new ~= 0 and new ~= tree, true)
t.eq(
  "target: ... which takes a file",
  vim.wo[new].winfixbuf or vim.bo[vim.api.nvim_win_get_buf(new)].buftype ~= "",
  false
)
t.eq("target: and the tree stays", vim.bo[vim.api.nvim_win_get_buf(tree)].filetype, "neo-tree")
t.eq(
  "target: a window that is gone is telescope's business",
  target({ original_win_id = editor }),
  0
)

vim.cmd.cd("/")
t.finish("telescope_selection_spec")
