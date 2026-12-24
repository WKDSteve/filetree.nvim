-- TESTS/smart_rename_lsp_spec.lua -- the edits language servers send for a rename (stand-in clients).
--
--   nvim --clean --headless -u NONE -l TESTS/smart_rename_lsp_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
require("filetree.refs").setup({ enabled = false })
local smart_rename = require("filetree.features.fileops.smart_rename")
smart_rename.setup({ enabled = true, use_safety = false, keymap = false }, t.adapter)

local clients = {}
vim.lsp.get_clients = function()
  return clients
end
---A server of `encoding` that replaces the characters `from`..`to` of line 1 of `rel` by `text`.
local function server(encoding, rel, from, to, text)
  return {
    offset_encoding = encoding,
    server_capabilities = { workspace = { fileOperations = { willRename = {} } } },
    request = function(_, _, _, handler)
      handler(nil, {
        documentChanges = {
          {
            textDocument = { uri = vim.uri_from_fname(t.path(rel)), version = vim.NIL },
            edits = {
              {
                range = {
                  start = { line = 0, character = from },
                  ["end"] = { line = 0, character = to },
                },
                newText = text,
              },
            },
          },
        },
      })
      return true
    end,
    notify = function() end,
  }
end

local new_name
require("ui.kit").input = function(o)
  o.on_submit(new_name)
end
local function rename(rel, name)
  new_name = name
  t.at(rel)
  smart_rename.rename_current()
end
local function line_of(rel)
  local buf = vim.fn.bufadd(t.path(rel))
  vim.fn.bufload(buf)
  return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]
end

-- "ü" is one unit in UTF-16 and two bytes: the old name starts at character 6, byte 7
t.put("old.ts", { "" })
t.put("user.ts", { "/*ü*/ old" })
clients = { server("utf-16", "user.ts", 6, 9, "new") }
rename("old.ts", "new.ts")
t.eq("the columns are read in the server's encoding", line_of("user.ts"), "/*ü*/ new")

t.put("one.ts", { "old" })
t.put("two.ts", { "old" })
clients = {
  server("utf-16", "one.ts", 0, 3, "neu"),
  server("utf-16", "two.ts", 0, 3, "neu"),
}
rename("new.ts", "neu.ts")
t.eq(
  "the edits of two servers both arrive",
  { line_of("one.ts"), line_of("two.ts") },
  { "neu", "neu" }
)
t.eq("... and the file is renamed", vim.uv.fs_stat(t.path("neu.ts")) ~= nil, true)

t.finish("smart_rename_lsp_spec")
