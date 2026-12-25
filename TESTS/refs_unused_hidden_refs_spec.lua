-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/refs_unused_hidden_refs_spec.lua -- uses that `refs unused` must not miss: a link in a UTF-16 file,
-- in a hidden folder, in a buffer with unsaved changes, one that is relative to the root of a package below
-- the swept folder, and one in a file the user's ripgrep configuration would leave out. The first three and
-- the package also for the check before the trash. Run with ripgrep on PATH and without: without it the
-- fallback walk is what searches. The trash is a stand-in, nothing leaves the scratch folder.
--
--   nvim --clean --headless -u NONE -l TESTS/refs_unused_hidden_refs_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

local sent = {} ---@type string[]
package.loaded["filetree.features.fileops.trash.platform"] = {
  available = function()
    return true
  end,
  send = function(path, cb)
    sent[#sent + 1] = vim.fs.basename(path)
    cb({ ok = true })
  end,
  send_batch = function(paths, cb)
    cb(vim.tbl_map(function(path)
      sent[#sent + 1] = vim.fs.basename(path)
      return { ok = true }
    end, paths))
  end,
}
local listed ---@type table[]?
local choose ---@type fun(entries: table[])?
package.loaded["filetree.util.refs_picker"] = {
  pick = function(entries, _, on_confirm)
    listed, choose = entries, on_confirm
  end,
}

local refs = require("filetree.refs")
local report = require("filetree.refs.report")
local trash = require("filetree.features.fileops.trash")

refs.setup({ providers = { markdown = true } })
trash.setup({ enabled = true, use_safety = false, confirm = false }, t.adapter)
require("filetree").feature = function(name)
  return name == "trash" and trash or nil
end

---@param cond fun(): boolean?
local function soon(cond)
  return (vim.wait(20000, cond, 5))
end

---The names on the list for the folder `rel`.
---@param rel string
---@return string[]?
local function list(rel)
  t.said, sent, listed, choose = {}, {}, nil, nil
  report.unused(t.path(rel))
  soon(function()
    return listed ~= nil or t.heard("unused in") or t.heard("nothing is offered")
  end)
  if not listed then return nil end
  local out = vim.tbl_map(function(entry)
    return vim.fs.basename(entry.file)
  end, listed)
  table.sort(out)
  return out
end

---A repository `name` with the pictures `used.png` and `orphan.png` in `name`/assets.
---@param name string
local function project(name)
  t.put(name .. "/.git/HEAD", { "ref: refs/heads/main" })
  t.put(name .. "/assets/used.png", { "PNG" })
  t.put(name .. "/assets/orphan.png", { "PNG" })
end

local LINK = "![u](assets/used.png)"
local ORPHAN = { "orphan.png" }

---@param rel string
local function put_utf16(rel)
  local file = assert(io.open(t.path(rel), "wb"))
  file:write("\255\254" .. vim.iconv("# Doc\r\n" .. LINK .. "\r\n", "utf-8", "utf-16le"))
  file:close()
end

---A buffer of `rel` holding the link, not saved.
---@param rel string
---@return integer
local function type_link(rel)
  vim.cmd.edit(vim.fn.fnameescape(t.path(rel)))
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { LINK })
  return vim.api.nvim_get_current_buf()
end

project("u16")
put_utf16("u16/doc.md")
t.eq("a link in a UTF-16 file counts", list("u16/assets"), ORPHAN)

project("hidden")
t.put("hidden/.github/README.md", { "![u](../assets/used.png)" })
t.eq("a link in a hidden folder counts", list("hidden/assets"), ORPHAN)

project("unsaved")
t.put("unsaved/doc.md", { "text" })
local buf = type_link("unsaved/doc.md")
t.eq("a link that is not saved yet counts", list("unsaved/assets"), ORPHAN)
vim.api.nvim_buf_delete(buf, { force = true })

project("new")
buf = type_link("new/note.md")
t.eq("... also in a file that is not on disk yet", list("new/assets"), ORPHAN)
vim.api.nvim_buf_delete(buf, { force = true })

-- a package below the swept folder: `/assets/used.png` means its own assets
t.put("mono/.git/HEAD", { "ref: refs/heads/main" })
t.put("mono/pk/package.json", { "{}" })
t.put("mono/pk/page.md", { "![u](/assets/used.png)" })
t.put("mono/pk/assets/used.png", { "PNG" })
t.put("mono/pk/assets/orphan.png", { "PNG" })
t.eq("a package below the swept folder: its root-relative link counts", list("mono"), ORPHAN)

-- the folder asked about is the repository itself: what lies above it is none of its search. It was, from
-- the project root of the parent folder, which with a stray marker up there is any amount of files
do
  local scan = require("filetree.refs.scan")
  local real = scan.candidates
  scan.candidates = function(root, needles, exts, cfg, cb, session)
    if vim.fs.normalize(root) == t.work then return cb({}, true) end
    return real(root, needles, exts, cfg, cb, session)
  end
  t.eq("a folder that is a project itself is not searched from its parent", list("mono"), ORPHAN)
  scan.candidates = real
end

project("rgrc")
t.put("rgrc/docs/a.md", { "![u](../assets/used.png)" })
t.put("ripgreprc", { "--max-depth=1" })
vim.env.RIPGREP_CONFIG_PATH = t.path("ripgreprc")
t.eq("the user's ripgrep configuration leaves no file out", list("rgrc/assets"), ORPHAN)
vim.env.RIPGREP_CONFIG_PATH = nil

-- ── the check before the trash sees the same uses ────────────────────────────
---@param name string
---@param use fun()  adds the use after the list was made
local function used_since(name, use)
  project(name)
  list(name .. "/assets")
  use()
  t.said = {}
  choose(listed)
  soon(function()
    return t.heard("Not sent to the trash")
  end)
  table.sort(sent)
  t.eq(name .. ": used by the time of the choice, not sent", sent, ORPHAN)
end

used_since("late-u16", function()
  put_utf16("late-u16/doc.md")
end)
used_since("late-unsaved", function()
  type_link("late-unsaved/note.md")
end)

t.finish("refs_unused_hidden_refs_spec")
