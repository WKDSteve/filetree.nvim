-- TESTS/refs_picker_auto_engine_spec.lua -- `refs.picker = "auto"` follows the engine set in pickers.nvim; without
-- such a choice the order of this plugin stays (telescope, fzf-lua, quickfix).
--
--   nvim --clean --headless -u NONE -l TESTS/refs_picker_auto_engine_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

local pick = require("lib.nvim.pick")
if type(pick.auto) ~= "function" then
  print("n/a  refs_picker_auto_engine_spec: this lib.nvim has no pick.auto")
  return
end

-- Stand-ins for both picker plugins: they only say which one was opened.
local opened
package.loaded["fzf-lua"] = {
  fzf_exec = function()
    opened = "fzf-lua"
  end,
  defaults = { actions = { files = {} } },
}
package.loaded["telescope"] = {}
package.loaded["telescope.finders"] = { new_table = function() end }
package.loaded["telescope.config"] = {
  values = { generic_sorter = function() end, grep_previewer = function() end },
}
package.loaded["telescope.pickers"] = {
  new = function()
    return {
      find = function()
        opened = "telescope"
      end,
    }
  end,
}

local refs_picker = require("filetree.util.refs_picker")
local refs = { { file = t.path("a.md"), line = 1, display = "a" } }
t.put("a.md", { "a" })

---@param prefer string
---@return string|nil
local function browse(prefer)
  opened = nil
  refs_picker.browse(refs, { prefer = prefer })
  return opened
end

t.eq("no choice in pickers.nvim", browse("auto"), "telescope")

local engine = "fzf-lua"
pick.register("filetree-spec", {
  engine = function()
    return engine
  end,
})
t.eq("the chosen engine goes first", browse("auto"), "fzf-lua")
t.eq("an engine set here is taken as it is", browse("telescope"), "telescope")
engine = "snacks"
t.eq("an engine without a list here changes nothing", browse("auto"), "telescope")

engine, opened = "fzf-lua", nil
refs_picker.pick(refs, { prefer = "auto" }, function() end, function() end)
t.eq("the selecting list follows too", opened, "fzf-lua")

pick.unregister("filetree-spec")
t.finish("refs_picker_auto_engine_spec")
