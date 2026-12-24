---@diagnostic disable: duplicate-set-field, need-check-nil
-- TESTS/uri_spec.lua -- Neovim 0.13 renames `vim.uri_*()` to `vim.uri.*()`. Where the new names exist filetree
-- calls no old one.
--
--   nvim --clean --headless -u NONE -l TESTS/uri_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
require("filetree.refs").setup({ enabled = false })

local modern = type(vim.uri) == "table"
local called = {}
for _, name in ipairs({ "from_fname", "to_fname" }) do
  local old = "uri_" .. name
  local real = vim[old]
  vim[old] = function(arg)
    local level = debug.getinfo(2, "S").what == "C" and 3 or 2 -- through `pcall`
    local from = debug.getinfo(level, "S").source:gsub("\\", "/")
    if from:find("/lua/filetree/", 1, true) then called[#called + 1] = old end
    return real(arg)
  end
  if not modern then
    vim.uri = vim.uri or {}
    vim.uri[name] = real
  end
end

t.put("plain/x.cs", { "old" })
local at = { line = 0, character = 0 }
local text = { range = { start = at, ["end"] = { line = 0, character = 3 } }, newText = "new" }
local of = vim.uri.from_fname(t.path("plain/x.cs"))
local _, changed =
  require("filetree.util.workspace_edit").apply({ changes = { [of] = { text } } }, "utf-16")
t.eq("the edit of a server is reported", changed, { t.path("plain/x.cs") })
vim.cmd("silent wall")
local cmd = require("filetree.features.system.file_clipboard.backend").build(
  "linux",
  { t.path("plain/x.cs") },
  {
    has = function()
      return true
    end,
    wayland = true,
  }
)
t.eq("a file list for the clipboard is made", cmd ~= nil and cmd.stdin:sub(1, 7), "file://")

vim.lsp.get_clients = function()
  return {
    {
      offset_encoding = "utf-16",
      server_capabilities = { workspace = { fileOperations = { willRename = {}, didRename = {} } } },
      request = function(_, _, _, handler)
        handler(nil, nil)
        return true
      end,
      notify = function() end,
    },
  }
end
require("ui.kit").input = function(o)
  o.on_submit("y.cs")
end
local rename = require("filetree.features.fileops.smart_rename")
rename.setup({ enabled = true, use_safety = false, keymap = false }, t.adapter)
t.at("plain/x.cs")
rename.rename_current()
t.eq("the rename with a server goes through", t.ls("plain"), { "y.cs" })
t.eq("no old name is called where the new ones exist", called, {})

t.finish("uri_spec")
