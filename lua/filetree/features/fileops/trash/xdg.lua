---@module 'filetree.features.fileops.trash.xdg'
---@brief The home trash of the freedesktop.org trash specification: its records.
---
--- An item `files/<name>` of the trash has a record `info/<name>.trashinfo` with the path it came from and the time
--- it was deleted. `<name>` is only the item's name in the trash: two files of the same name from different folders
--- are both there, one of them renamed. Which item is which is therefore only known from the records, never from
--- the names.

local uv = vim.uv or vim.loop

local M = {}

---The home trash (`$XDG_DATA_HOME/Trash`).
---@return string
function M.dir()
  local data = vim.env.XDG_DATA_HOME
  if not data or data == "" then data = vim.env.HOME .. "/.local/share" end
  return data .. "/Trash"
end

---A path as a record holds it: percent-encoded, the slashes kept.
---@param path string
---@return string
function M.encode(path)
  return (path:gsub("[^%w%-%._~/]", function(c)
    return string.format("%%%02X", c:byte())
  end))
end

---@param text string
---@return string
function M.decode(text)
  return (text:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

---@param file string
---@return string? path     Where the item came from.
---@return string? deleted  `YYYY-MM-DDThh:mm:ss`, local time.
local function read_record(file)
  local fd = io.open(file, "rb")
  if not fd then return nil end
  local text = fd:read("*a") or ""
  fd:close()
  local path, deleted
  for line in text:gmatch("[^\r\n]+") do
    path = path or line:match("^Path=(.+)$")
    deleted = deleted or line:match("^DeletionDate=(%S+)")
  end
  return path and M.decode(path) or nil, deleted
end

---@param deleted string?
---@return integer? epoch
local function epoch_of(deleted)
  local y, mo, d, h, mi, s = (deleted or ""):match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if not y then return nil end
  return os.time({ year = y, month = mo, day = d, hour = h, min = mi, sec = s })
end

---@class Filetree.Trash.XdgItem
---@field stem string  Its name in the trash.
---@field file string  The item itself.
---@field info string  Its record.

---The item that came from one of `paths` (spellings of the same place): the one deleted last, of those deleted
---between `since` and `till` (epoch seconds, either may be nil). nil when no record says so.
---@param paths string[]
---@param since integer?
---@param till integer?
---@return Filetree.Trash.XdgItem?
function M.find(paths, since, till)
  local dir = M.dir()
  local best, best_at, best_written
  local ok, iter, state, first = pcall(vim.fs.dir, dir .. "/info")
  if not ok then return nil end
  for name in iter, state, first do
    local stem = name:match("^(.+)%.trashinfo$")
    local info = dir .. "/info/" .. name
    local path, deleted = nil, nil
    if stem then
      path, deleted = read_record(info)
    end
    if path and vim.tbl_contains(paths, path) and uv.fs_lstat(dir .. "/files/" .. stem) then
      local at = epoch_of(deleted)
      -- a record without a readable time cannot be told from an older one of the same path
      local in_time = at and (not since or at >= since) and (not till or at <= till)
      if in_time then
        -- the time has whole seconds: two of the same second are told apart by when the records were written
        local stat = uv.fs_stat(info)
        local written = stat and (stat.mtime.sec + stat.mtime.nsec / 1e9) or 0
        if not best or at > best_at or (at == best_at and written > best_written) then
          best, best_at, best_written =
            { stem = stem, file = dir .. "/files/" .. stem, info = info }, at, written
        end
      end
    end
  end
  return best
end

---Take a free name in the trash for `path` and write its record, as the specification asks for: the record first,
---created exclusively, then the item. The caller moves the item to `file`, and removes `info` when that fails.
---@param path string
---@return Filetree.Trash.XdgItem? item
---@return string? err
function M.reserve(path)
  local dir = M.dir()
  vim.fn.mkdir(dir .. "/files", "p", 448) -- 0700
  vim.fn.mkdir(dir .. "/info", "p", 448)
  local base = vim.fn.fnamemodify(path, ":t")
  local err
  for i = 1, 10000 do
    local stem = i == 1 and base or (base .. "." .. i)
    local file, info = dir .. "/files/" .. stem, dir .. "/info/" .. stem .. ".trashinfo"
    -- an item without a record (an older version of this plugin left such) holds its name as well
    if not uv.fs_lstat(file) then
      local fd, why, code = uv.fs_open(info, "wx", 384) -- 0600
      if fd then
        local text = ("[Trash Info]\nPath=%s\nDeletionDate=%s\n"):format(
          M.encode(path),
          os.date("%Y-%m-%dT%H:%M:%S")
        )
        local written = uv.fs_write(fd, text, 0)
        uv.fs_close(fd)
        if written == #text then return { stem = stem, file = file, info = info } end
        uv.fs_unlink(info)
        return nil, "could not write " .. info
      end
      err = why
      if code ~= "EEXIST" then break end
    end
  end
  return nil, err or "no free name in the trash"
end

return M
