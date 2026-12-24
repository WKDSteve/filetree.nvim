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

-- "no version" is `null` (vim.NIL, as above) or left out: Neovim 0.11 raises on the one, 0.12 on the other
t.put("one.ts", { "old" })
clients = { server("utf-16", "two.ts", 0, 3, "neo") }
local request = clients[1].request
clients[1].request = function(self, method, params, handler)
  return request(self, method, params, function(err, result)
    result.documentChanges[1].textDocument.version = nil
    handler(err, result)
  end)
end
rename("neu.ts", "neo.ts")
t.eq("an edit without a version arrives", line_of("two.ts"), "neo")
rename("neo.ts", "neu.ts")

-- ── servers that do not answer ────────────────────────────────────────────────

local function there(rel)
  vim.wait(1000, function()
    return vim.uv.fs_stat(t.path(rel)) ~= nil
  end, 10)
  return vim.uv.fs_stat(t.path(rel)) ~= nil
end
smart_rename.LSP_TIMEOUT_MS = 50
local silent = server("utf-16", "one.ts", 0, 3, "xxx")
local late
silent.request = function(_, _, _, handler)
  late = handler
  return true
end
clients = { silent }
rename("neu.ts", "n1.ts")
t.eq("a server that hangs does not keep the file from being renamed", there("n1.ts"), true)
if late then late(nil, { documentChanges = {} }) end
t.eq("... and its late answer changes nothing", there("n1.ts"), true)

smart_rename.LSP_TIMEOUT_MS = 60000
silent.request = function()
  return false
end
rename("n1.ts", "n2.ts")
t.eq("nor does one that is shutting down", there("n2.ts"), true)

-- the name was free when it was typed, and is taken when the server answers
silent.request = function(_, _, _, handler)
  t.put("n3.ts", { "THEIRS" })
  handler(nil, nil)
  return true
end
rename("n2.ts", "n3.ts")
t.eq("a file that came to lie there meanwhile stays", t.cat("n3.ts"), "THEIRS")
t.eq("... and so does the one to be renamed", there("n2.ts"), true)
t.answer = "Overwrite"
rename("n2.ts", "n3.ts")
t.eq("with Overwrite it is replaced", vim.uv.fs_stat(t.path("n2.ts")), nil)

-- ── a dangling link ───────────────────────────────────────────────────────────

if vim.fn.has("win32") == 0 then
  clients = {}
  assert(vim.uv.fs_symlink("nowhere", t.path("dangling")))
  t.answer = "Cancel"
  rename("one.ts", "dangling")
  t.eq("a dangling link is not replaced unasked", vim.uv.fs_readlink(t.path("dangling")), "nowhere")
end

t.finish("smart_rename_lsp_spec")
