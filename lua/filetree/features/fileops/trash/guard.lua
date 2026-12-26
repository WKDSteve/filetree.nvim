---@module 'filetree.features.fileops.trash.guard'
---@brief Nothing that was to go to the Windows Recycle Bin is deleted for good without a word.
---@description
--- Windows reports success for an item it deleted for good, because the drive has no Recycle Bin (a network drive with
--- a letter, a USB stick), the bin is switched off, the item is larger than the bin, or something in a folder has a path
--- of 260 characters or more. So:
---
---   * A file gets a second hard link beside it while the program runs. A move into the bin keeps both links; after a
---     delete the one beside is one short, and becomes the file again.
---     That count is only believed where it is Windows' own, on a drive of this machine. Over the network and from WSL it
---     can be an old one: there a file is only sent like a folder, and its second link stays when anything is unclear.
---   * A folder, a symlink, and a file on a file system without hard links have no such safety. They are only sent when
---     the drive is sure to have a bin: a fixed one (`drive_of` here, the drive's type and the settings of the bin in
---     the script of `trash.platform`). Otherwise they stay, and the caller asks.
---
--- Both hold for a Windows drive seen from WSL, too. Every other system trash refuses what it cannot take, so there
--- the items are handed on as they are.

local file_id = require("filetree.util.file_id")
local platform = require("filetree.util.platform")
local trash = require("filetree.features.fileops.trash.platform")
local fsops = require("lib.nvim.cross.fs.mutate")

local uv = vim.uv or vim.loop
local M = {}

---@class Filetree.Trash.Held
---@field path string
---@field guard string    The second link.
---@field nlink integer   How many links there are while `path` is where it was, or in the bin.
---@field ino integer
---@field dev integer
---@field sure boolean    Whether the link count is up to date at any time (`counts_links`).

---Whether deleting `path` is up to Windows.
---@param path string
---@return boolean
function M.windows_side(path)
  if platform.is_wsl() then return trash.wsl_windows_side(path) end
  return platform.is_windows() and true or false
end

---The folder `path` really lies in, and the letter of its drive. No letter for a network path, also behind a mapped
---letter or a link.
---@param path string
---@return string? dir
---@return string? letter
local function drive(path)
  if platform.is_windows() then path = (path:gsub("\\", "/")) end
  local dir = uv.fs_realpath(vim.fs.dirname(path))
  if not dir then return nil end
  return dir, (dir .. "/"):match(platform.is_wsl() and "^/mnt/(%a)/" or "^(%a):[/\\]")
end

---Whether the number of links of `path` is always the true one: on a drive of this machine, seen from Windows. Over the
---network (SMB) and in WSL (`/mnt/<letter>`) attributes are cached, and a file that is gone can still have two.
---@param path string
---@return boolean
function M.counts_links(path)
  return not platform.is_wsl() and select(2, drive(path)) ~= nil
end

---Whether `h.path` is there, asked for by opening it: attributes may be cached, an open is not.
---@param h Filetree.Trash.Held
---@return boolean
local function opens(h)
  local fd = uv.fs_open(h.path, "r", 0)
  if not fd then return false end
  local stat = uv.fs_fstat(fd)
  uv.fs_close(fd)
  return stat ~= nil and stat.ino == h.ino and stat.dev == h.dev
end

---Give every regular file of `paths` a second link.
---@param paths string[]
---@param skip table<integer, any>?  Those with an entry here get none.
---@return table<integer, Filetree.Trash.Held> held  By the index in `paths`; nothing for one that has no such safety.
---@return table<integer, string> why  Why it has none.
function M.hold(paths, skip)
  local linked, held, why = {}, {}, {}
  for i, path in ipairs(paths) do
    local stat = uv.fs_lstat(path)
    if skip and skip[i] then
      why[i] = "it is left out"
    elseif not M.windows_side(path) then
      why[i] = "it is not on a Windows drive"
    elseif not stat or stat.type ~= "file" then
      why[i] = "it is not a regular file"
    else
      local guard = ("%s.keep-%d-%d"):format(path, uv.os_getpid(), uv.hrtime())
      local ok, err = uv.fs_link(path, guard)
      if ok then
        linked[i] = guard
      else
        why[i] = tostring(err)
      end
    end
  end
  -- counted once all are there: two of `paths` can be links of one file
  for i, guard in pairs(linked) do
    local here, there = uv.fs_lstat(paths[i]), uv.fs_lstat(guard)
    if here and there and there.nlink >= 2 and here.ino == there.ino and here.dev == there.dev then
      held[i] = {
        path = paths[i],
        guard = guard,
        nlink = there.nlink,
        ino = there.ino,
        dev = there.dev,
        sure = M.counts_links(paths[i]),
      }
    else
      uv.fs_unlink(guard)
      why[i] = "no hard links"
    end
  end
  return held, why
end

---After the program: what became of each held file, which is put back where it would have been lost. This decides, not
---what the program said.
---@param held table<integer, Filetree.Trash.Held>
---@param results table<integer, TrashResult>  What the program said.
---@return table<integer, TrashResult>
function M.settle(held, results)
  local fate, out = {}, {}
  -- all are looked at before the first link is touched: two of them can be links of one file
  for i, h in pairs(held) do
    local here, keep = uv.fs_lstat(h.path), uv.fs_lstat(h.guard)
    local ok = results[i] ~= nil and results[i].ok
    if here and here.ino == h.ino and here.dev == h.dev then
      -- The number alone is no proof (`file_id`). When the rest does not agree, a stranger lies there or the
      -- attributes are old: nothing is concluded then, and the second link stays.
      -- The path cannot decide here (the two are two names of one file), the count can: the held file has the
      -- second link, a file newly put there has none.
      local same = not keep or (here.nlink >= 2 and file_id.same(here, keep, true))
      -- not sure: only when it can be opened
      fate[i] = same and (h.sure or opens(h)) and "untouched" or "unclear"
    elseif not keep then
      fate[i] = "unknown"
    elseif keep.nlink < h.nlink then
      fate[i] = "deleted" -- an old count is too high, never too low
    else
      -- not sure: only when the program says so, too; it was sent with the check for a bin
      fate[i] = (h.sure or ok) and "kept" or "unclear"
    end
  end
  for i, h in pairs(held) do
    local said = results[i] or {}
    if fate[i] == "untouched" then
      uv.fs_unlink(h.guard)
      local err = said.err or "it is still there after the trash program"
      out[i] = { ok = false, path = h.path, err = err }
    elseif fate[i] == "kept" then
      uv.fs_unlink(h.guard)
      out[i] = { ok = true }
    elseif fate[i] == "unclear" then
      -- the last link there may be: never removed
      out[i] = {
        ok = false,
        path = h.guard,
        err = "nobody can tell whether it is in the trash; it is kept as " .. h.guard,
      }
    elseif fate[i] == "unknown" then
      out[i] = { ok = false, err = "it is gone, and nobody can tell whether it is in the trash" }
    else
      -- something new at the old place is not overwritten: then the file stays under the other name
      local back = not uv.fs_lstat(h.path) and fsops.rename_file(h.guard, h.path)
      local err = "the trash program would have deleted it for good: there is no trash for it"
      if not back then err = err .. "; it is kept as " .. h.guard end
      out[i] = {
        ok = false,
        path = back and h.path or h.guard,
        err = err,
        no_trash = back and "put back" or nil,
      }
    end
  end
  return out
end

---The letter of the drive `path` really lies on. nil when there is none (a network path, also behind a mapped letter
---or a link) or when another volume is mounted below that letter: nobody can tell then whether it has a bin.
---@param path string
---@return string?
function M.drive_of(path)
  local dir, letter = drive(path)
  if not dir or not letter then return nil end
  local top = uv.fs_stat(platform.is_wsl() and "/mnt/" .. letter or letter .. ":/")
  local here = uv.fs_stat(dir)
  return top and here and top.dev == here.dev and letter:upper() or nil
end

---What the trash program has in hand: the items and their second links.
---@type table<string, true>
local busy = {}

---Whether `path`, or something in it, is being deleted right now: a second `d` on it, or on its second link, which the
---tree may show meanwhile, must not start another run.
---@param path string
---@return boolean
local function in_hand(path)
  if busy[path] then return true end
  for other in pairs(busy) do
    if vim.startswith(other, path .. "/") then return true end
  end
  return false
end

---Whether Windows takes `path` for another item: it drops a dot or a blank at the end of a name, and `x.`, made in WSL,
---would send the `x` beside it.
---@param path string
---@return boolean
local function read_differently(path)
  for name in path:gmatch("[^/\\]+") do
    if name:find("[. ]$") and name ~= "." and name ~= ".." then return true end
  end
  return false
end

---Leaving Neovim waits for the program, 10 s at most: otherwise the second links stay behind.
local function wait_on_leave()
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = vim.api.nvim_create_augroup("FiletreeTrashGuard", { clear = true }),
    desc = "filetree: wait for the Recycle Bin",
    callback = function()
      vim.wait(10000, function()
        return next(busy) == nil
      end, 20)
    end,
  })
end

---`trash.platform.send`/`send_batch` for all of `paths`, except that nothing is deleted for good. An item that stays
---for want of a bin has `no_trash` set in its result.
---@param paths string[]
---@param cb fun(results: TrashResult[])  One per path, same order.
function M.send(paths, cb)
  local results, sent, index, drives = {}, {}, {}, {}
  local drives_of = {} ---@type table<integer, string>  for those that are only sent when their drive has a bin
  for i, path in ipairs(paths) do
    if in_hand(path) then
      results[i] = { ok = false, err = "it is being deleted already" }
    elseif M.windows_side(path) and read_differently(path) then
      results[i] =
        { ok = false, err = "Windows reads a name that ends in a dot or a blank as another one" }
    end
  end
  for i, path in ipairs(paths) do
    if not results[i] and M.windows_side(path) and not M.counts_links(path) then
      drives_of[i] = M.drive_of(path)
      if not drives_of[i] then results[i] = trash.unsure() end
    end
  end
  local held = M.hold(paths, results)
  for i, path in ipairs(paths) do
    if not results[i] and not held[i] and not drives_of[i] and M.windows_side(path) then
      drives_of[i] = M.drive_of(path)
      if not drives_of[i] then results[i] = trash.unsure() end
    end
    if not results[i] then
      sent[#sent + 1] = path
      index[#sent] = i
      drives[#sent] = drives_of[i]
    end
  end
  if #sent == 0 then return cb(results) end

  local taken = {}
  for _, i in ipairs(index) do
    if M.windows_side(paths[i]) then taken[#taken + 1] = paths[i] end
    if held[i] then taken[#taken + 1] = held[i].guard end
  end
  for _, path in ipairs(taken) do
    busy[path] = true
  end
  if #taken > 0 then wait_on_leave() end

  local answered = false
  local function settle(said)
    if answered then return end
    answered = true
    for n, i in ipairs(index) do
      results[i] = said[n] or { ok = false, err = "unknown error" }
    end
    -- not started for want of a bin: nothing to find out
    for i, h in pairs(held) do
      if results[i].no_trash then
        uv.fs_unlink(h.guard)
        held[i] = nil
      end
    end
    for i, result in pairs(M.settle(held, results)) do
      results[i] = result
    end
    for _, path in ipairs(taken) do
      busy[path] = nil
    end
    cb(results)
  end
  local ran, raised = pcall(function()
    if #paths > 1 then return trash.send_batch(sent, settle, drives) end
    trash.send(sent[1], function(result)
      settle({ result })
    end, nil, drives[1])
  end)
  if not ran then
    if answered then error(raised, 0) end -- not the program's: whoever got the answer raised
    local err = tostring(raised)
    settle(vim.tbl_map(function()
      return { ok = false, err = err }
    end, sent))
  end
end

return M
