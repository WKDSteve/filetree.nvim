-- TESTS/refs_files_spec.lua -- which files and buffers a rename rewrites, and that every other byte stays.
--
--   nvim --clean --headless -u NONE -l TESTS/refs_files_spec.lua

local p =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/refs_project.lua")
local t = p.t
local REF, NEW = 'require("a.b")', 'require("a.c")'
local B, C = "lua/a/b.lua", "lua/a/c.lua"

p.setup({ providers = { ts_js = true } })

---A project where `files` refer to lua/a/b.lua.
---@param files table<string, string>
local function project(files)
  p.project(vim.tbl_extend("force", { [B] = "" }, files))
end
local function rename()
  p.move({ [B] = C })
end

---@param rel string
---@return integer buf
local function open(rel)
  vim.cmd.edit(vim.fn.fnameescape(t.path("p/" .. rel)))
  return vim.api.nvim_get_current_buf()
end
---@param buf integer
---@return string
local function text(buf)
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end
local function wipe()
  vim.cmd("silent! %bwipeout!")
end

---@param rel string
---@return string
local function bytes(rel)
  local f = assert(io.open(t.path("p/" .. rel), "rb"))
  local all = f:read("*a")
  f:close()
  return all
end

-- ── Bytes ─────────────────────────────────────────────────────────────────────

for title, form in pairs({
  ["CRLF"] = "local x\r\n%s\r\n",
  ["no newline at the end"] = "local x\n%s",
  ["blank lines at the end"] = "local x\n%s\n\n\n",
  ["a BOM"] = "\239\187\191%s\n",
  ["no UTF-8, mixed line ends"] = 's = "\252\255"\n%s\r\nlocal y\n',
}) do
  project({})
  local f = assert(io.open(t.path("p/x.lua"), "wb"))
  f:write((form:format(REF)))
  f:close()
  rename()
  t.eq("only the reference changes: " .. title, bytes("x.lua"), (form:format(NEW)))
end

-- ── Buffers ───────────────────────────────────────────────────────────────────

project({ ["[x].lua"] = REF })
local buf = open("[x].lua")
vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "-- unsaved" })
rename()
t.eq("a buffer keeps its unsaved text", text(buf), "-- unsaved\n" .. NEW)
t.eq("... which is not saved", p.cat("[x].lua"), REF)
wipe()

project({ ["x.lua"] = REF, ["x.lua.bak"] = "" })
open("x.lua.bak")
rename()
t.eq("a buffer of a similar name", p.cat("x.lua"), NEW)
wipe()

project({ ["x.lua"] = REF })
buf = open("x.lua")
vim.bo[buf].filetype = ""
rename()
t.eq("a buffer without a filetype", text(buf), NEW)
wipe()

project({ ["x.lua"] = REF })
buf = open("x.lua")
vim.bo[buf].modifiable = false
rename()
t.eq("a buffer that cannot be changed: the file is", p.cat("x.lua"), NEW)
t.eq(
  "... and the buffer shows it, locked as before",
  { text(buf), vim.bo[buf].modifiable },
  { NEW, false }
)
p.refs.undo()
t.eq(
  "... undone as well",
  { text(buf), p.cat("x.lua"), vim.bo[buf].modifiable },
  { REF, REF, false }
)
wipe()

project({})
local others = {}
for name, listed in pairs({ ["preview.lua"] = false, ["gitsigns:///p/.git/:0:x.lua"] = true }) do
  local other = vim.api.nvim_create_buf(listed, not listed)
  vim.api.nvim_buf_set_name(other, name)
  vim.api.nvim_buf_set_lines(other, 0, -1, false, { REF })
  others[#others + 1] = other
end
rename()
t.eq("buffers that are no files", vim.tbl_map(text, others), { REF, REF })
wipe()

-- ── Files ─────────────────────────────────────────────────────────────────────

local deep = 'import a from "../../../u"'
p.project({ ["u.ts"] = "", ["pkg/node_modules/q/x.ts"] = deep, ["x.ts"] = 'import a from "./u"' })
p.move({ ["u.ts"] = "v.ts" })
t.eq("node_modules, however deep", p.cat("pkg/node_modules/q/x.ts"), deep)
t.eq("... the file beside it follows", p.cat("x.ts"), 'import a from "./v"')

p.project({ ["lua/a/tags/b.lua"] = "", ["x.lua"] = 'require("a.tags.b")' })
p.move({ ["lua/a/tags"] = "lua/a/labels" })
t.eq("a folder named like a filetype", p.cat("x.lua"), 'require("a.labels.b")')

if vim.fn.has("win32") == 0 then
  project({ ["real/x.lua"] = REF })
  assert(vim.uv.fs_chmod(t.path("p/real/x.lua"), 384))
  assert(vim.uv.fs_link(t.path("p/real/x.lua"), t.path("p/hard.lua")))
  rename()
  t.eq("a hard link stays one", { p.cat("real/x.lua"), p.cat("hard.lua") }, { NEW, NEW })
  t.eq("... and the mode", vim.uv.fs_stat(t.path("p/real/x.lua")).mode % 512, 384)
else
  print("  n/a  hard links and modes need a POSIX file system")
end

vim.fn.delete(t.path("outside"), "rf")
t.put("outside/x.lua", { REF })
project({ ["x.lua"] = REF })
if vim.uv.fs_symlink(t.path("outside"), t.path("p/link"), { dir = true, junction = true }) then
  rename()
  t.eq("a link out of the project is not followed", t.cat("outside/x.lua"), REF)
  t.eq("... the project is", p.cat("x.lua"), NEW)
  vim.uv.fs_unlink(t.path("p/link"))
else
  print("  n/a  a link out of the project: no symlinks or junctions here")
end

p.done()
t.finish("refs_files_spec")
