---@module 'filetree.features.fileops.trash.recycle'
---@brief Put something into the trash, or leave it where it is: never delete it for good.
---@description
--- `trash.platform` hands an item to the system's program and believes its answer. That is not enough for something
--- nobody asked to delete (what `U` replaces): Windows reports success for an item it deleted for good, because the
--- drive has no Recycle Bin (a network drive with a letter, a USB stick), the bin is switched off, or the item is
--- larger than the bin.
---
---   * Linux and macOS: moved into the trash in-process, with one rename. That either puts it there whole or fails;
---     it fails on another file system than the trash, too.
---   * Windows: only a file, and only with a second hard link beside it while the program runs. A move into the bin
---     keeps both links; after a delete the one beside is the last, and becomes the file again. A folder and a symlink
---     have no such safety, so they are left alone; so is everything on a Windows drive seen from WSL.

local platform = require("filetree.util.platform")
local trash = require("filetree.features.fileops.trash.platform")
local xdg = require("filetree.features.fileops.trash.xdg")
local fsops = require("lib.nvim.cross.fs.mutate")

local uv = vim.uv or vim.loop
local M = {}

---How long the trash program may take (ms) before it is ended.
M.TIMEOUT_MS = 120000

---@return string
local function mac_trash()
  return vim.env.HOME .. "/.Trash"
end

---The device `path` is on, or its nearest folder that exists.
---@param path string
---@return integer?
local function device(path)
  while true do
    local stat = uv.fs_stat(path)
    if stat then return stat.dev end
    local up = vim.fs.dirname(path)
    if not up or up == path then return nil end
    path = up
  end
end

---Whether `put` has a chance with `path`. false is certain; true can still end in "left where it is".
---@param path string
---@return boolean
function M.possible(path)
  if platform.is_wsl() and trash.wsl_windows_side(path) then return false end
  if platform.is_windows() then
    local stat = uv.fs_lstat(path)
    return path:match("^[/\\][/\\]") == nil and stat ~= nil and stat.type == "file"
  end
  local dir = platform.is_mac() and mac_trash() or xdg.dir()
  local here = device(vim.fs.dirname(path))
  return here ~= nil and here == device(dir)
end

---@param path string
---@return boolean ok
---@return string? err
local function move_xdg(path)
  local item, why = xdg.reserve(path)
  if not item then return false, "no trash record: " .. tostring(why) end
  local ok, err = uv.fs_rename(path, item.file)
  if not ok then uv.fs_unlink(item.info) end
  return ok and true or false, err
end

---@param path string
---@return boolean ok
---@return string? err
local function move_mac(path)
  local dir, name = mac_trash(), vim.fs.basename(path)
  local file, n = dir .. "/" .. name, 1
  while uv.fs_lstat(file) do
    n = n + 1
    file = ("%s/%s %d"):format(dir, name, n)
  end
  local ok, err = uv.fs_rename(path, file)
  return ok and true or false, err
end

---@param path string
---@param cb fun(result: Filetree.Trash.Recycled)
local function send_guarded(path, cb)
  local guard = ("%s.keep-%d-%d"):format(path, uv.os_getpid(), uv.hrtime())
  local linked, link_err = uv.fs_link(path, guard)
  local held = linked and uv.fs_lstat(guard)
  if not held or held.nlink < 2 then
    if linked then uv.fs_unlink(guard) end
    return cb({
      ok = false,
      path = path,
      err = "it could not be made sure that it is kept: " .. tostring(link_err or "no hard links"),
    })
  end
  local answered = false
  local function settle(result)
    if answered then return end
    answered = true
    if uv.fs_lstat(path) then
      uv.fs_unlink(guard)
      local err = result.err or "it is still there after the trash program"
      return cb({ ok = false, path = path, err = err })
    end
    local now = uv.fs_lstat(guard)
    if now and now.nlink >= held.nlink then
      uv.fs_unlink(guard)
      return cb({ ok = true })
    end
    local back = fsops.rename_file(guard, path)
    cb({
      ok = false,
      path = back and path or guard,
      err = "the trash program would have deleted it for good: there is no trash for it",
    })
  end
  local ran, raised = pcall(trash.send, path, settle, M.TIMEOUT_MS)
  if not ran then settle({ ok = false, err = tostring(raised) }) end
end

---@class Filetree.Trash.Recycled
---@field ok boolean     It is in the trash.
---@field err string?    Why not.
---@field path string?   Where it lies then.

---Put `path` into the trash. When that does not work, or nobody can tell whether it would be kept there, it stays.
---@param path string  Absolute, without a trailing slash.
---@param cb fun(result: Filetree.Trash.Recycled)  Called once.
function M.put(path, cb)
  if not M.possible(path) then
    return cb({ ok = false, path = path, err = "there is no trash for it" })
  end
  if platform.is_windows() then return send_guarded(path, cb) end
  local ran, ok, err = pcall(platform.is_mac() and move_mac or move_xdg, path)
  if ran and ok then return cb({ ok = true }) end
  cb({ ok = false, path = path, err = tostring(ran and err or ok) })
end

return M
