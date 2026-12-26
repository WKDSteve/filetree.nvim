---@module 'filetree.features.fileops.trash.xdg'
---@brief The home trash of the freedesktop.org trash specification: its records.
---
--- An item `files/<name>` of the trash has a record `info/<name>.trashinfo` with the path it came from and the time
--- it was deleted. `<name>` is only the item's name in the trash: two files of the same name from different folders
--- are both there, one of them renamed. Which item is which is therefore only known from the records, never from
--- the names.

local path_util = require("filetree.util.path")

local uv = vim.uv or vim.loop

local M = {}

---@param path string
---@return boolean
local function is_absolute(path)
  if vim.startswith(path, "/") then return true end
  return package.config:sub(1, 1) == "\\" and path:find("^%a:[/\\]") ~= nil
end

---The home trash (`$XDG_DATA_HOME/Trash`). The specification has a relative `$XDG_DATA_HOME` ignored: taken as it is,
---the trash lay wherever Neovim happened to be.
---@return string
function M.dir()
  local data = vim.env.XDG_DATA_HOME
  if not data or not is_absolute(data) then
    local home = vim.env.HOME
    if not home or home == "" then home = uv.os_homedir() or "" end
    -- no home folder: a relative path, which nothing is moved to (`put`); never one below the root
    if not is_absolute(home) then home = "." end
    data = home .. "/.local/share"
  end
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
---between `since` and `till` (epoch seconds, either may be nil). nil when no record says so. With `accept`, only an
---item it takes: a path and a time do not tell two deletes of one path apart.
---@param paths string[]
---@param since integer?
---@param till integer?
---@param accept (fun(file: string): boolean)?  Given the item in the trash.
---@return Filetree.Trash.XdgItem?
function M.find(paths, since, till, accept)
  local dir = M.dir()
  local best, best_at, best_written
  for name in path_util.entries(dir .. "/info") do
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
      if in_time and (not accept or accept(dir .. "/files/" .. stem)) then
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

---Make the folders of the trash. nil, or why they are not there.
---@param dir string
---@return string? err
local function make_dirs(dir)
  for _, sub in ipairs({ "/files", "/info" }) do
    -- mkdir raises; 448 is 0700
    local ok, err = pcall(vim.fn.mkdir, dir .. sub, "p", 448)
    local stat = uv.fs_stat(dir .. sub)
    if not stat or stat.type ~= "directory" then
      return "cannot make " .. dir .. sub .. (ok and "" or (": " .. tostring(err)))
    end
  end
end

-- the longest name that leaves room for ".trashinfo" where a name has 255 bytes, and the shortest one still tried
local LONGEST, SHORTEST = 255 - #".trashinfo", 32

---`name` cut to at most `n` bytes, never inside a UTF-8 character.
---@param name string
---@param n integer
---@return string
local function cut(name, n)
  if #name <= n then return name end
  -- at most three bytes of a character follow its first one; a name that is not UTF-8 is cut where it is
  for i = n, math.max(1, n - 3), -1 do
    local after = name:byte(i + 1)
    if after < 128 or after >= 192 then return name:sub(1, i) end
  end
  return name:sub(1, n)
end

---Take a free name in the trash for `path` and write its record, as the specification asks for: the record first,
---created exclusively, then the item. The caller moves the item to `file`, and removes `info` when that fails.
---@param path string
---@return Filetree.Trash.XdgItem? item
---@return string? err
function M.reserve(path)
  local dir = M.dir()
  local no_dirs = make_dirs(dir)
  if no_dirs then return nil, no_dirs end
  local base = vim.fn.fnamemodify(path, ":t")
  local err
  -- a name too long for its record is shortened: the record keeps the whole path, so it comes back as it was
  local room, i = LONGEST, 1
  while i <= 10000 do
    local count = i == 1 and "" or ("." .. i)
    local stem = cut(base, room - #count) .. count
    local file, info = dir .. "/files/" .. stem, dir .. "/info/" .. stem .. ".trashinfo"
    -- an item without a record (an older version of this plugin left such) holds its name as well
    if not uv.fs_lstat(file) then
      local fd, why, code = uv.fs_open(info, "wx", 384) -- 0600
      if fd then
        local text = ("[Trash Info]\nPath=%s\nDeletionDate=%s\n"):format(
          M.encode(path),
          os.date("%Y-%m-%dT%H:%M:%S")
        )
        local written, write_err = uv.fs_write(fd, text, 0)
        local closed, close_err = uv.fs_close(fd)
        if written == #text and closed then return { stem = stem, file = file, info = info } end
        uv.fs_unlink(info)
        return nil,
          "could not write " .. info .. ": " .. tostring(write_err or close_err or "cut short")
      end
      err = why
      if code == "ENAMETOOLONG" and room > SHORTEST then
        -- a file system with shorter names than most: the same number again, with less of the name
        room, i = math.max(SHORTEST, math.floor(room * 3 / 4)), i - 1
      elseif code ~= "EEXIST" then
        if code == "ENAMETOOLONG" then
          err = "the trash takes no name this long, not even cut short (" .. tostring(why) .. ")"
        end
        break
      end
    end
    i = i + 1
  end
  return nil, err or "no free name in the trash"
end

---`path` with the links of the folders that exist followed. The last part stays as it is written when `keep_last` (a
---link that goes to the trash is moved itself, not what it points at).
---@param path string
---@param keep_last boolean
---@return string
local function resolved(path, keep_last)
  local rest = {} ---@type string[]
  local head = path
  if keep_last then
    rest[1], head = vim.fs.basename(head), vim.fs.dirname(head)
  end
  while true do
    local real = uv.fs_realpath(head)
    if real then
      head = real
      break
    end
    local up = vim.fs.dirname(head)
    if up == head then break end
    table.insert(rest, 1, vim.fs.basename(head))
    head = up
  end
  for _, part in ipairs(rest) do
    head = (head:gsub("/$", "")) .. "/" .. part
  end
  return head
end

---The list of what is mounted where, as Linux has it. A spec points it at a list of its own.
M.MOUNTINFO = "/proc/self/mountinfo"

---The mount points of `M.MOUNTINFO`; nil where there is no such list (not Linux, no /proc). The fifth field of a line
---is the point, with a blank, a tab, a newline and a backslash written as `\ooo` (octal).
---@return string[]?
local function mount_points()
  local fd = io.open(M.MOUNTINFO, "rb")
  if not fd then return nil end
  local text = fd:read("*a") or ""
  fd:close()
  local points = {}
  for line in text:gmatch("[^\n]+") do
    local point = line:match("^%S+ %S+ %S+ %S+ (%S+)")
    if point then
      points[#points + 1] = point:gsub("\\([0-7][0-7][0-7])", function(octal)
        return string.char(tonumber(octal, 8))
      end)
    end
  end
  return points
end

---`path` in a message: one line, whatever its name holds.
---@param path string
---@return string
local function shown(path)
  return (path:gsub("%c", "?"))
end

---The same question where there is no list of mounts (macOS, Windows): every folder in the tree of `path` has to lie on
---the device of the folder that holds `path`. A Windows volume mounted into a folder looks like a folder, and only its
---device tells. A part that cannot be looked at is a refusal. Links are not followed: a delete removes them themselves.
---@param path string  Absolute, not a link.
---@return string? why
local function other_device(path)
  local stat = uv.fs_lstat(path)
  local parent = uv.fs_stat(vim.fs.dirname(path))
  if not stat or not parent then return "it cannot be looked at" end
  if stat.dev ~= parent.dev then return "it is a mount point" end
  local folders = stat.type == "directory" and { path } or {}
  while #folders > 0 do
    local folder = table.remove(folders)
    local scan, scan_err = uv.fs_scandir(folder)
    if not scan then return "not all of it can be read (" .. shown(tostring(scan_err)) .. ")" end
    while true do
      local name, kind = uv.fs_scandir_next(scan)
      if not name then break end
      -- what a scan calls a link may be a mounted volume: `fs_lstat` decides
      if kind ~= "file" then
        local child = (folder:gsub("/$", "")) .. "/" .. name
        local found, err = uv.fs_lstat(child)
        if not found then return "not all of it can be read (" .. shown(tostring(err)) .. ")" end
        if found.type == "directory" then
          if found.dev ~= stat.dev then
            return "a file system is mounted below it (" .. shown(child) .. ")"
          end
          folders[#folders + 1] = child
        end
      end
    end
  end
end

---Why `path` must stay for what is mounted: a rename takes a mount below a folder along, and emptying the trash then
---removes what is on the mounted file system; a delete for good goes into it at once. Asked by `put`, by `recycle` for
---what `U` replaces, and before anything is deleted for good.
---@param path string  Absolute.
---@return string? why
function M.mounted(path)
  -- a link is moved or removed itself, whatever it points at
  local stat = uv.fs_lstat(path)
  if not stat or stat.type == "link" then return nil end
  -- the list has real paths
  -- with a slash at the end a link is followed, by a delete as well
  local item = path:find("./$") and uv.fs_realpath(path) or resolved(path, true)
  local points = mount_points()
  if not points then return other_device(item) end
  for _, point in ipairs(points) do
    if point == item then return "it is a mount point" end
    if vim.startswith(point, item .. "/") then
      return "a file system is mounted below it (" .. shown(point) .. ")"
    end
  end
end

---Why `path` must not go to the trash: it is the trash, lies in it, or holds it. Asked before anything is made, so that
---a refusal leaves no folder behind in what was to be deleted.
---@param path string  Absolute, without a trailing slash.
---@return string? why
local function refusal(path)
  local trash = M.dir()
  if not is_absolute(trash) then return "there is no home folder for the trash" end
  local function within(inner, outer)
    return inner == outer or vim.startswith(inner, (outer:gsub("/$", "")) .. "/")
  end
  for _, dir in ipairs({ trash, resolved(trash, false) }) do
    for _, item in ipairs({ path, resolved(path, true) }) do
      if within(item, dir) then return "it is the trash or lies in it" end
      if within(dir, item) then return "the trash lies in it" end
    end
  end
end

---Move `path` into the home trash: with one rename, which either moves it whole or not at all. Nothing is ever copied
---and nothing removed, so on every failure the item is where it was. On another file system than the trash the rename
---is refused: the specification wants a trash on that file system then, and there is none here.
---
---A link is moved itself, never what it points at. A mount point, and a folder with one below it, stay.
---@param path string  Absolute.
---@return boolean ok
---@return string? err
function M.put(path)
  local source = #path > 1 and (path:gsub("/+$", "")) or path
  local name = source:match("[^/]*$")
  if not is_absolute(source) or source == "/" or name == "." or name == ".." then
    return false, "not a path that can go to the trash"
  end
  local there, stat_err = uv.fs_lstat(source)
  if not there then return false, tostring(stat_err) end
  local why = refusal(source) or M.mounted(source)
  if why then return false, why end
  local item, no_record = M.reserve(source)
  if not item then return false, "no trash record: " .. tostring(no_record) end
  local ok, err, code = uv.fs_rename(source, item.file)
  if ok then return true end
  uv.fs_unlink(item.info)
  if code == "EXDEV" then
    return false, "it is on another file system than the trash (" .. M.dir() .. ")"
  end
  return false, tostring(err)
end

return M
