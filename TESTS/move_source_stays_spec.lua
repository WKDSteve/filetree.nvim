---@diagnostic disable: need-check-nil
-- TESTS/move_source_stays_spec.lua -- a move to another file system that copies and cannot remove the source (the
-- folder is read-only) is a failure, not a move. On a real file system, /dev/shm being the other one.
--
--   nvim --clean --headless -u NONE -l TESTS/move_source_stays_spec.lua

local uv = vim.uv or vim.loop
local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

local shm = uv.fs_stat("/dev/shm")
if uv.os_uname().sysname ~= "Linux" or not shm or shm.dev == uv.fs_stat(t.work).dev then
  print("n/a  no second file system at /dev/shm")
  return
end
if uv.getuid() == 0 then
  print("n/a  root removes from a read-only folder")
  return
end

local other = assert(uv.fs_mkdtemp("/dev/shm/filetree-move-XXXXXX"))
local locked = t.work .. "/locked"
local src, dst = locked .. "/a.txt", other .. "/a.txt"
vim.fn.mkdir(locked, "p")
vim.fn.writefile({ "content" }, src)
assert(uv.fs_chmod(locked, 320)) -- 0500

local seen = {}
vim.api.nvim_create_autocmd("User", {
  pattern = "FiletreeChanged",
  callback = function(args)
    seen[#seen + 1] = args.data.op
  end,
})

local ran, why = pcall(function()
  local ok, err = require("filetree.util.mutate").move(src, dst)
  t.eq("it is not a move", ok, false)
  t.eq("the message says so", (err or ""):find("still there", 1, true) ~= nil, true)
  t.eq("the source stays", vim.fn.readfile(src)[1], "content")
  t.eq("the copy stays", vim.fn.readfile(dst)[1], "content")
  t.eq("the tree hears of a copy, not of a move", table.concat(seen, ","), "copy")
end)

uv.fs_chmod(locked, 448)
vim.fn.delete(other, "rf")
if not ran then error(why) end
t.finish("move_source_stays_spec")
