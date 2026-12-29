-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields
-- TESTS/hooks_emit_spec.lua -- the hooks_api bus is actually fed: trash,
-- move, copy_move, smart_rename and rename_batch emit before_/after_ events through util.hooks.
--
--   nvim --clean --headless -u NONE -l TESTS/hooks_emit_spec.lua

-- never the Neovim folders of the person, also when started directly (TESTS/own_dirs.lua)
local own_dirs =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/own_dirs.lua")

local this = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(this, ":p:h:h")
vim.opt.rtp:prepend(root)
for _, dep in ipairs({ "lib.nvim", "ui.nvim" }) do
  for _, candidate in ipairs({
    vim.env[dep:upper():gsub("%.", "_") .. "_DIR"] or "",
    vim.fn.fnamemodify(root, ":h") .. "/" .. dep,
    root .. "/.deps/" .. dep,
    own_dirs.data .. "/lazy/" .. dep,
  }) do
    if candidate ~= "" and vim.fn.isdirectory(candidate .. "/lua") == 1 then
      vim.opt.rtp:prepend(candidate)
      break
    end
  end
end

local passed, failed = 0, 0
local function eq(name, got, want)
  if vim.deep_equal(got, want) then
    passed = passed + 1
    print("  ok   " .. name)
  else
    failed = failed + 1
    print(("  FAIL %s: got %s, want %s"):format(name, vim.inspect(got), vim.inspect(want)))
  end
end

local bus = require("filetree.features.infra.hooks_api")
local hooks = require("filetree.util.hooks")
local ft = require("filetree")

-- Without a bus the helper is a silent no-op.
eq("no bus: emit is a no-op", hooks.emit("before_delete", { path = "x" }), 0)

-- With the bus active, events reach subscribers; a failing subscriber does not break the emitter.
local real_feature = ft.feature
ft.feature = function(name)
  if name == "hooks_api" then return bus end
  return real_feature(name)
end
bus.clear()
local seen = {}
for _, ev in ipairs({
  "before_delete",
  "after_delete",
  "before_move",
  "after_move",
  "before_copy",
  "after_copy",
}) do
  bus.on(ev, function(d)
    seen[#seen + 1] = { ev, d }
  end)
end
eq("bus on: emit reaches the handler", hooks.emit("before_delete", { path = "p" }), 1)
eq("payload arrives", seen[1], { "before_delete", { path = "p" } })
bus.on("before_move", function()
  error("subscriber blew up")
end)
eq(
  "a raising subscriber does not raise out",
  pcall(hooks.emit, "before_move", { src = "a", dst = "b" }),
  true
)
seen = {}

-- trash (permanent mode: no OS trash involved) emits before_/after_delete.
local trash = require("filetree.features.fileops.trash")
trash.setup({ enabled = true, mode = "permanent", confirm = false }, { refresh = function() end })
local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
local f = dir .. "/gone.txt"
vim.fn.writefile({ "x" }, f)
local done_ok
trash.delete(f, function(ok)
  done_ok = ok
end)
vim.wait(2000, function()
  return done_ok ~= nil
end)
eq("delete succeeded", done_ok, true)
eq("delete emitted before then after", {
  seen[1] and seen[1][1],
  seen[1] and seen[1][2].path == f,
  seen[2] and seen[2][1],
  seen[2] and seen[2][2].ok,
}, { "before_delete", true, "after_delete", true })

-- move and copy_move carry emit sites (their I/O needs a live tree adapter).
local function src_of(rel)
  return table.concat(vim.fn.readfile(root .. "/lua/filetree/features/fileops/" .. rel), "\n")
end
local mv, cm = src_of("move/init.lua"), src_of("copy_move/init.lua")
eq(
  "move emits before/after_move",
  mv:find('hooks.emit("before_move"', 1, true) ~= nil
    and mv:find('hooks.emit("after_move"', 1, true) ~= nil,
  true
)
eq(
  "copy_move emits copy and move events",
  cm:find('hooks.emit("after_copy"', 1, true) ~= nil
    and cm:find('hooks.emit("after_move"', 1, true) ~= nil,
  true
)

-- ── smart_rename and rename_batch: once per item, around the move ─────────────
require("filetree.refs").setup({ enabled = false })
local mutate = require("filetree.util.mutate")
local real_move = mutate.move
dir = vim.fs.normalize(dir)
local function put(name)
  vim.fn.writefile({ name }, dir .. "/" .. name)
  return dir .. "/" .. name
end
---The events so far as "event src>dst ok", with the names only and whether `src` was there at that moment.
local function events()
  return vim.tbl_map(function(e)
    local d = e[2]
    local text = ("%s %s>%s"):format(e[1], vim.fs.basename(d.src), vim.fs.basename(d.dst))
    return d.ok == nil and text or (text .. " " .. tostring(d.ok))
  end, seen)
end
local there = {}
bus.on("before_move", function(d)
  there[#there + 1] = vim.uv.fs_stat(d.src) ~= nil and vim.uv.fs_stat(d.dst) == nil
end)
bus.on("after_move", function(d)
  if d.ok then there[#there + 1] = vim.uv.fs_stat(d.dst) ~= nil end
end)

local node, nodes, typed, answer
local adapter = {
  get_current_node = function()
    return node
  end,
  get_visible_nodes = function()
    return nodes
  end,
  refresh = function() end,
}
require("ui.kit").input = function(o)
  o.on_submit(typed)
end
package.loaded["filetree.util.confirm_choice"] = function(_, _, cb)
  cb(answer)
end
-- the name of who holds a locked file is not what is asked here
package.loaded["filetree.util.lock_hint"] = {
  explain = function(err, _, cb)
    cb(tostring(err))
  end,
}
vim.notify = function() end

local smart_rename = require("filetree.features.fileops.smart_rename")
smart_rename.setup({ enabled = true, use_safety = false, keymap = false }, adapter)
local function rename(from, to)
  seen, there = {}, {}
  node, typed = { path = put(from), type = "file" }, to
  smart_rename.rename_current()
  return events()
end
eq(
  "smart_rename emits before and after",
  rename("one", "uno"),
  { "before_move one>uno", "after_move one>uno true" }
)
eq("... before the move and after it", there, { true, true })
eq("... with full paths", seen[1] and seen[1][2], { src = dir .. "/one", dst = dir .. "/uno" })
put("taken")
answer = "Cancel"
eq("smart_rename declined: no event", rename("two", "taken"), {})
mutate.move = function()
  return false, "EACCES"
end
eq(
  "smart_rename failed: ok = false",
  rename("three", "drei"),
  { "before_move three>drei", "after_move three>drei false" }
)
mutate.move = real_move

local rename_batch = require("filetree.features.fileops.rename_batch")
rename_batch.setup({ enabled = true, use_safety = false, keymap = false }, adapter)
local function rename_all(from, to)
  seen, there = {}, {}
  nodes = vim.tbl_map(function(name)
    return { path = put(name), type = "file" }
  end, from)
  rename_batch.open()
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(buf, 2, -1, false, to)
  vim.cmd("silent write")
  if vim.api.nvim_buf_is_valid(buf) then vim.api.nvim_buf_delete(buf, { force = true }) end
  return events()
end
eq(
  "rename_batch emits before and after for each renamed item",
  rename_all({ "a", "b", "c" }, { "a1", "b", "c1" }),
  {
    "before_move a>a1",
    "after_move a>a1 true",
    "before_move c>c1",
    "after_move c>c1 true",
  }
)
eq("... before the move and after it", there, { true, true, true, true })
eq("rename_batch refused (a name is taken): no event", rename_all({ "d" }, { "taken" }), {})
mutate.move = function(src, dst)
  if vim.fs.basename(src) == "e" then return false, "EACCES" end
  return real_move(src, dst)
end
eq(
  "rename_batch, one of two fails: each says how it went",
  rename_all({ "e", "f" }, { "e1", "f1" }),
  {
    "before_move e>e1",
    "after_move e>e1 false",
    "before_move f>f1",
    "after_move f>f1 true",
  }
)
mutate.move = real_move

ft.feature = real_feature
bus.clear()
vim.fn.delete(dir, "rf")

print(("\nfiletree.nvim hooks_emit_spec: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
  vim.cmd("cq")
else
  vim.cmd("qa!")
end
