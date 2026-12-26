-- TESTS/batch_cost_spec.lua -- what a batch of many items costs: the lookups grow with the items, not with
-- their square. Counted are calls, no time is taken.
--
--   nvim --clean --headless -u NONE -l TESTS/batch_cost_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
require("filetree.refs").setup({ enabled = false })
local path = require("filetree.util.path")

---Count the calls of `tbl[name]` while `fn` runs; `wanted` picks the ones that count.
local function calls(tbl, name, fn, wanted)
  local real, n = tbl[name], 0
  tbl[name] = function(...)
    if not wanted or wanted(...) then n = n + 1 end
    return real(...)
  end
  local ok, err = pcall(fn)
  tbl[name] = real
  assert(ok, err)
  return n
end

-- ── delete all at once ────────────────────────────────────────────────────────

local platform = require("filetree.features.fileops.trash.platform")
local trash = require("filetree.features.fileops.trash")
local sent
platform.available = function()
  return true
end
platform.send_batch = function(paths, cb)
  sent = paths
  cb(vim.tbl_map(function(p)
    assert(vim.uv.fs_rename(p, p .. ".in-bin"))
    return { ok = true }
  end, paths))
end
trash.setup({ enabled = true, confirm = false }, t.adapter)

local N = 40
local marked = {}
for i = 1, N do
  t.put(("d%d/in"):format(i), { "" })
  t.put(("f%d"):format(i), { "" })
  vim.list_extend(
    marked,
    { t.path(("d%d"):format(i)), t.path(("d%d/in"):format(i)), t.path(("f%d"):format(i)) }
  )
end
for i = 1, 3 do
  t.put(("open%d/buffer"):format(i), { "" })
  vim.cmd.badd(vim.fn.fnameescape(t.path(("open%d/buffer"):format(i))))
end

local normkey_name = "lib.nvim.fs.normkey"
local normkey, resolved = require(normkey_name), 0
package.loaded[normkey_name] = function(...)
  resolved = resolved + 1
  return normkey(...)
end
local spelled = calls(path, "slashify", function()
  trash.delete_current({ paths = marked })
end)
package.loaded[normkey_name] = normkey

t.eq("folders and the files outside them are sent", #sent, 2 * N)
t.eq("everything counts as deleted", t.heard(("Moved %d/%d to trash"):format(3 * N, 3 * N)), true)
-- every item against every folder would be some ten thousand
t.eq("paths are spelled a few times each", spelled < 20 * #marked, true)
-- the folders of the three open buffers, not once per deleted item (which would be more than 200)
t.eq("folders are resolved once for the batch", resolved < #sent + 20, true)

-- ── the list of references ────────────────────────────────────────────────────

local picker = require("filetree.util.refs_picker")
local refs = {}
for i = 1, 200 do
  refs[i] = {
    file = t.path("refs/f" .. math.ceil(i / 10)),
    line = (i - 1) % 10 + 1,
    col = 1,
    display = "x",
  }
end
refs[#refs + 1] =
  { file = refs[1].file, line = refs[1].line, col = 5, display = "second on that line" }
local kept
picker.pick(refs, { prefer = "quickfix" }, function(k)
  kept = k
end, function() end)
local compared = calls(path, "slashify", function()
  picker.qf_confirm()
end)
t.eq("every row of the list is answered", #kept, #refs)
t.eq(
  "two references on one line: the first answers both rows",
  { kept[#kept].col, kept[1].col },
  { 1, 1 }
)
t.eq("rows are not compared with every reference", compared < 4 * #refs, true)

-- ── batch rename ──────────────────────────────────────────────────────────────

local rename_batch = require("filetree.features.fileops.rename_batch")
rename_batch.setup({ enabled = true, use_safety = false, keymap = false }, t.adapter)
local report = require("filetree.refs")
local real_handle = report.handle_result
local moves
report.handle_result = function(scan, got, opts, done)
  moves = vim.deepcopy(got)
  return real_handle(scan, got, opts, done)
end

local function rename(rels, names)
  t.nodes = vim.tbl_map(t.node_of, rels)
  rename_batch.open()
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(buf, 2, -1, false, names)
  vim.cmd("silent write")
  if vim.api.nvim_buf_is_valid(buf) then vim.api.nvim_buf_delete(buf, { force = true }) end
end

local rels, names = {}, {}
for i = 1, 30 do
  rels[i] = "ren/old" .. i
  names[i] = "new" .. i
  t.put(rels[i], { "" })
end
local prefix = t.path("ren/")
local nested = calls(vim, "startswith", function()
  rename(rels, names)
end, function(_, start)
  return start:sub(1, #prefix) == prefix and start:sub(-1) == "/"
end)
t.eq("all files are renamed", #t.ls("ren"), 30)
t.eq("a renamed file is not asked what lies below it", nested, 0)

t.put("in/dir/file", { "" })
rename({ "in/dir", "in/dir/file" }, { "moved", "renamed" })
t.eq(
  "a renamed folder takes what was renamed in it along",
  moves[t.path("in/dir/file")],
  t.path("in/moved/renamed")
)

t.finish("batch_cost_spec")
