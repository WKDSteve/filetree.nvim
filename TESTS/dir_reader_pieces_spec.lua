-- TESTS/dir_reader_pieces_spec.lua -- the answer for a large folder comes through the shared memory in one piece:
-- every further piece costs a wait of the thread and one of the loop (tens of milliseconds on Windows).
--
--   nvim --clean --headless -u NONE -l TESTS/dir_reader_pieces_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
local has_ffi, ffi = pcall(require, "ffi")
if not has_ffi then
  print("n/a  no ffi: there is no shared memory")
  return
end

local reader = require("filetree.util.dir_reader")
reader._shared = true
-- the thread gets this as bytecode: 20,000 entries of 100 bytes, some 2 MiB, and no folder is read
reader._list = function()
  return "+\0" .. ("file/" .. ("x"):rep(100) .. "\0"):rep(20000)
end

local pieces = 0
local real_string = ffi.string
ffi.string = function(...)
  pieces = pieces + 1
  return real_string(...)
end

local found
local taken = reader.scandir(t.work, function(_, entries)
  found = entries and #entries or -1
end)
t.eq("the question is taken", taken, true)
vim.wait(30000, function()
  return found ~= nil
end, 1)
ffi.string = real_string

t.eq("every entry arrives", found, 20000)
t.eq("in one piece", pieces, 1)

t.finish("dir_reader_pieces_spec")
