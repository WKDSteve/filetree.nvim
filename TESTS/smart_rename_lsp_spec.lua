-- TESTS/smart_rename_lsp_spec.lua -- the edits language servers send for a rename (stand-in clients).
--
--   nvim --clean --headless -u NONE -l TESTS/smart_rename_lsp_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
local questions = {}
local meanwhile ---@type fun()?  runs while the question is open
package.loaded["filetree.util.confirm_choice"] = function(question, choices, cb, opts)
  questions[#questions + 1] = { text = question, choices = choices, opts = opts or {} }
  if meanwhile then meanwhile() end
  cb(t.answer)
end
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
            textDocument = {
              uri = require("lib.nvim.uri").from_fname(t.path(rel)),
              version = vim.NIL,
            },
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
t.eq("written to after Overwrite was chosen, it stays as well", there("n2.ts"), true)
silent.request = function(_, _, _, handler)
  handler(nil, nil)
  return true
end
rename("n2.ts", "n3.ts")
t.eq("with Overwrite it is replaced", vim.uv.fs_stat(t.path("n2.ts")), nil)

-- ── an edit that cannot be applied ────────────────────────────────────────────

local uis = vim.api.nvim_list_uis
vim.api.nvim_list_uis = function()
  return { {} }
end

local function change_of(rel, text, version, line)
  return {
    textDocument = { uri = require("lib.nvim.uri").from_fname(t.path(rel)), version = version },
    edits = {
      {
        range = {
          start = { line = line or 0, character = 0 },
          ["end"] = { line = line or 0, character = 3 },
        },
        newText = text,
      },
    },
  }
end
---A server called `name` that answers with these document changes.
local function changes(name, list)
  local s = server("utf-16", "one.ts", 0, 0, "")
  s.name = name
  s.request = function(_, _, _, handler)
    handler(nil, { documentChanges = list })
    return true
  end
  return s
end
local BROKEN = { kind = "no such kind" }
local result
---Rename `rel` with these servers, from fresh files; `result` is what the caller is told.
local function attempt(rel, name, answer, servers)
  vim.cmd("silent! %bwipeout!")
  t.put(rel, { "FILE" })
  for _, user in ipairs({ "u1.ts", "u2.ts", "u3.ts" }) do
    t.put(user, { "old" })
  end
  t.said, questions, result = {}, {}, "not called"
  t.answer, clients, new_name = answer, servers, name
  t.at(rel)
  smart_rename.rename_current(function(err)
    result = err or "renamed"
  end)
end
local function is_there(rel)
  return vim.uv.fs_stat(t.path(rel)) ~= nil
end

attempt("a.ts", "b.ts", nil, { changes("first", { BROKEN }) })
t.eq(
  "a failed edit: the file is not renamed unasked",
  { is_there("a.ts"), is_there("b.ts") },
  { true, false }
)
t.eq("... it is asked, once", #questions, 1)
local asked = questions[1] or { choices = {}, opts = {} }
t.eq("... Cancel has the focus", asked.choices[asked.opts.default], "Cancel")
t.eq("... and a key meant for the tree is no answer", asked.opts.unprompted, true)
t.eq("... the message names the server", t.heard("first could not update the references"), true)
t.eq("... and names no file as changed", t.heard("Already changed"), false)
t.eq("... and the caller gets the reason", result:find("a.ts is not renamed", 1, true) ~= nil, true)

attempt("a.ts", "b.ts", "Rename the file only", { changes("first", { BROKEN }) })
t.eq(
  "... renamed after a yes",
  { is_there("a.ts"), is_there("b.ts"), result },
  { false, true, "renamed" }
)
vim.fn.delete(t.path("b.ts"))

-- half applied: u1 is changed, then the edit fails
attempt(
  "a.ts",
  "b.ts",
  "Cancel",
  { changes("half", { change_of("u1.ts", "new", 0), BROKEN, change_of("u2.ts", "new", 0) }) }
)
t.eq("a half applied edit: not renamed", is_there("a.ts"), true)
t.eq("... the message names the file that is changed", t.heard("u1.ts (not saved)"), true)
t.eq(
  "... and so does the question",
  questions[1] and questions[1].text:find("u1.ts (not saved)", 1, true) ~= nil,
  true
)
t.eq("... and not the one that is not", t.heard("u2.ts"), false)

-- of three servers the second fails
attempt("a.ts", "b.ts", "Cancel", {
  changes("one", { change_of("u1.ts", "new", 0) }),
  changes("two", { BROKEN }),
  changes("three", { change_of("u3.ts", "new", 0) }),
})
t.eq("one of three servers fails: one question", #questions, 1)
t.eq("... the message names it", t.heard("two could not update the references"), true)
t.eq("... and what the server before it has changed", t.heard("u1.ts (not saved)"), true)
t.eq(
  "... and nothing is changed after it",
  { line_of("u1.ts"), line_of("u3.ts") },
  { "new", "old" }
)

-- a file the edit creates is on the disk at once
attempt("a.ts", "b.ts", "Cancel", {
  changes(
    "creates",
    { { kind = "create", uri = require("lib.nvim.uri").from_fname(t.path("made.ts")) }, BROKEN }
  ),
})
t.eq("a file created before the error is named", t.heard("made.ts"), true)
t.eq("... as one that is on the disk", t.heard("made.ts (not saved)"), false)

-- Neovim leaves out a document that is newer than the edit, without an error
attempt("a.ts", "b.ts", "Cancel", {})
local buf = vim.fn.bufadd(t.path("u1.ts"))
vim.fn.bufload(buf)
vim.lsp.util.buf_versions[buf] = 5
questions, clients = {}, { changes("late", { change_of("u1.ts", "new", 3) }) }
vim.fn.delete(t.path("b.ts"))
t.put("a.ts", { "FILE" })
smart_rename.rename_current()
t.eq(
  "an outdated edit: not renamed unasked",
  { is_there("a.ts"), is_there("b.ts"), #questions },
  { true, false, 1 }
)

-- the name is taken while the question is open
attempt("a.ts", "b.ts", "Cancel", {})
vim.fn.delete(t.path("b.ts"))
t.put("a.ts", { "FILE" })
clients = { changes("first", { BROKEN }) }
t.answer = "Rename the file only"
local ask = vim.api.nvim_list_uis
vim.api.nvim_list_uis = function()
  t.put("b.ts", { "THEIRS" })
  return { {} }
end
smart_rename.rename_current()
vim.api.nvim_list_uis = ask
t.eq(
  "a file that came to lie there during the question stays",
  { t.cat("a.ts"), t.cat("b.ts") },
  { "FILE", "THEIRS" }
)
vim.fn.delete(t.path("b.ts"))

-- nobody there to ask
vim.api.nvim_list_uis = function()
  return {}
end
attempt(
  "a.ts",
  "b.ts",
  "Rename the file only",
  { changes("half", { change_of("u1.ts", "new", 0), BROKEN }) }
)
t.eq(
  "without a UI: no question, not renamed",
  { #questions, is_there("a.ts"), is_there("b.ts") },
  { 0, true, false }
)
t.eq(
  "... the caller gets the reason and the changed file",
  result:find("half could not", 1, true) ~= nil and result:find("u1.ts", 1, true) ~= nil,
  true
)

local refusing = changes("refuses", {})
refusing.request = function(_, _, _, handler)
  handler({ code = -32603, message = "no project" }, nil)
  return true
end
attempt("a.ts", "b.ts", nil, { refusing })
t.eq(
  "a server that answers with an error: renamed, and said",
  { result, t.heard("no project") },
  { "renamed", true }
)
vim.api.nvim_list_uis = uis
vim.fn.delete(t.path("b.ts"))

-- ── a dangling link ───────────────────────────────────────────────────────────

if vim.fn.has("win32") == 0 then
  clients = {}
  assert(vim.uv.fs_symlink("nowhere", t.path("dangling")))
  t.answer = "Cancel"
  rename("one.ts", "dangling")
  t.eq("a dangling link is not replaced unasked", vim.uv.fs_readlink(t.path("dangling")), "nowhere")
end

-- ── "Overwrite" is about the file that was there when it was asked ─────────────

clients = {}
t.put("ow/from.ts", { "FROM" })
t.put("ow/to.ts", { "ASKED" })
t.said, t.answer = {}, "Overwrite"
meanwhile = function()
  -- the old one is renamed away, so its file number cannot be used again
  assert(vim.uv.fs_rename(t.path("ow/to.ts"), t.path("ow/away")))
  t.put("ow/to.ts", { "ANOTHER FILE" })
end
rename("ow/from.ts", "to.ts")
meanwhile = nil
t.eq(
  "a target swapped while asked stays, and so does the source",
  { t.cat("ow/to.ts"), t.cat("ow/from.ts") },
  { "ANOTHER FILE", "FROM" }
)
t.eq("... and it is said why", t.heard("not what the question was about"), true)
rename("ow/from.ts", "to.ts")
t.eq("asked again and nothing changed: replaced", t.cat("ow/to.ts"), "FROM")

t.finish("smart_rename_lsp_spec")
