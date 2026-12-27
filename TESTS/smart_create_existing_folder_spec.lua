-- TESTS/smart_create_existing_folder_spec.lua -- a folder that is there is not reported as created.
--
--   nvim --clean --headless -u NONE -l TESTS/smart_create_existing_folder_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
dofile(here .. "/fake_clipboard.lua")
local t = dofile(here .. "/fake_tree.lua")

local answer
package.loaded["ui.kit"] = {
  input = function(opts)
    opts.on_submit(answer)
  end,
}
local smart_create = require("filetree.features.fileops.smart_create")
smart_create.setup({ enabled = true, keymap = false }, t.adapter)

t.put("p/old/keep.txt", { "K" })
t.at("p")

answer = "old/"
t.said = {}
smart_create.create()
t.eq("an existing folder is said to exist", t.heard("Already exists"), true)
t.eq("... and not to have been created", t.heard("Created directory"), false)

answer = "fresh/"
t.said = {}
smart_create.create()
t.eq("a new folder is reported as created", t.heard("Created directory"), true)
t.eq("... and is there", vim.fn.isdirectory(t.path("p/fresh")), 1)

t.finish("smart_create_existing_folder_spec")
