---@module 'filetree.features.infra.safety.backup'
---@brief File backup engine — copies files to a backup directory before destructive operations.

local notify = require("filetree.util.notify").create("[filetree.safety.backup]")
local path = require("filetree.util.path")
local globbable = require("lib.nvim.fs.globbable")

local M = {}

---@type FiletreeSafetyConfig
local _cfg = {}

---@type string  resolved backup directory
local _dir = ""

---The backup folder of `config`, whether it exists or not.
---@param config? FiletreeSafetyConfig
---@return string
function M.dir_of(config)
  local dir = config and config.backup_dir
  return dir and path.to_absolute(dir) or (vim.fn.stdpath("data") .. "/filetree/backups")
end

---Initialize and create the backup directory.
---@param config FiletreeSafetyConfig
function M.init(config)
  _cfg = config
  _dir = M.dir_of(config)
  if vim.fn.isdirectory(_dir) == 0 then vim.fn.mkdir(_dir, "p") end
end

---What tells the backups of `src` from those of every other file: `init.lua` lies in many folders.
---A path spelled another way (through a linked folder) counts as another file: that keeps more, never less.
---@param src string
---@return string  16 hex digits
local function source_id(src)
  local full = path.to_unix(src)
  if #full > 1 then full = (full:gsub("/+$", "")) end
  return vim.fn.sha256(full):sub(1, 16)
end

---The file name part of a backup. The id and the time go in front of it, and a file name has at most
---255 bytes: a very long one is cut (on a character), the id still says whose backup it is.
---@param src string
---@return string
local function label(src)
  local base = path.basename((src:gsub("[/\\]+$", "")))
  if #base <= 200 then return base end
  return base:sub(1, 200 + vim.str_utf_start(base, 201))
end

---@class Filetree.Safety.Backup
---@field name string  Name in the backup folder.
---@field ts   string  Its time, `YYYYmmdd_HHMMSS`.
---@field n    integer Which one within that second (1, 2, ...).

---The backups of exactly `src`, oldest first. A name is only taken for one when its time, the id of `src`
---and the name of `src` all fit: anything else in the folder is somebody else's, the backups of older
---versions (`<time>_<name>`, which do not say from which folder they came) included.
---@param src string
---@return Filetree.Safety.Backup[]
local function own_backups(src)
  local tail = source_id(src) .. "_" .. label(src)
  local out = {}
  for name in vim.fs.dir(_dir) do
    local ts, rest = name:match("^(%d%d%d%d%d%d%d%d_%d%d%d%d%d%d)_(.*)$")
    if ts and rest:sub(1, #tail) == tail then
      local suffix = rest:sub(#tail + 1)
      local n = suffix == "" and 1 or tonumber(suffix:match("^_(%d+)$"))
      if n then out[#out + 1] = { name = name, ts = ts, n = n } end
    end
  end
  -- by number, not by name: "_10" sorts before "_2"
  table.sort(out, function(x, y)
    if x.ts ~= y.ts then return x.ts < y.ts end
    return x.n < y.n
  end)
  return out
end

---Return a unique backup destination path for `src`.
---Format: <backup_dir>/<timestamp>_<id of the source path>_<basename>, with _2, _3, ... for more
---than one in the same second
---@param src string  Absolute source path.
---@return string
local function backup_path(src)
  local ts = tostring(os.date("%Y%m%d_%H%M%S"))
  -- After the last one of this second, not the first free number: a pruned one leaves its number free,
  -- and the new backup would count as the oldest.
  local n = 1
  for _, b in ipairs(own_backups(src)) do
    if b.ts == ts then n = b.n + 1 end
  end
  local want = ("%s/%s_%s_%s"):format(_dir, ts, source_id(src), label(src))
  local dst = n == 1 and want or ("%s_%d"):format(want, n)
  while vim.uv.fs_lstat(dst) do
    n = n + 1
    dst = ("%s_%d"):format(want, n)
  end
  return dst
end

---Copy a file or a whole directory in-process (filetree.util.copy_tree, the same copy a paste
---uses): a backup starts no program. `xcopy` once asked whether a target that does not exist yet
---names a file or a directory, and with nobody to answer every backup failed.
---@param src string
---@param dst string
---@return boolean
local function copy(src, dst)
  return (require("filetree.util.copy_tree").copy(src, dst))
end

---Create a backup of `src`.
---@param src string  Absolute path of the file or directory to back up.
---@return string?    Path of the created backup, or nil on failure.
function M.create(src)
  if _cfg.dry_run then
    notify.info("[dry-run] would back up: " .. src)
    return src
  end
  if vim.fn.filereadable(src) == 0 and vim.fn.isdirectory(src) == 0 then
    notify.warn("backup: source does not exist: " .. src)
    return nil
  end
  local dst = backup_path(src)
  if not copy(src, dst) then
    notify.error("backup failed: " .. src .. " → " .. dst)
    return nil
  end
  M.prune(src, dst)
  return dst
end

---Remove the oldest backups of `src` beyond `max_backups`. Those of other files are not counted and not
---touched, and neither is `keep`, the one just made (the clock may have been set back since the others).
---@param src string
---@param keep? string  Path of a backup that stays.
function M.prune(src, keep)
  local max = _cfg.max_backups or 5
  local own = own_backups(src)
  local excess = #own - max
  for _, b in ipairs(own) do
    if excess <= 0 then return end
    local file = _dir .. "/" .. b.name
    if file ~= keep or max == 0 then
      pcall(vim.fn.delete, file, vim.fn.isdirectory(file) == 1 and "rf" or "")
      excess = excess - 1
    end
  end
end

---@class Filetree.Safety.Usage
---@field exists   boolean
---@field count    integer  Entries of the folder: files and whole folders, one per backup.
---@field bytes    integer  What they hold together, links not followed.
---@field complete boolean  false: the time was over, `bytes` is what was added up until then.
---@field errors   string[] What could not be read.

---What the backup folder `dir` holds. The entries are always counted; adding up their sizes stops after
---`budget_ms`, so that a folder with a million files does not hold up who asks.
---@param dir string
---@param budget_ms integer
---@return Filetree.Safety.Usage
function M.usage(dir, budget_ms)
  local uv = vim.uv
  local out = { exists = true, count = 0, bytes = 0, complete = true, errors = {} }
  local deadline = uv.hrtime() + budget_ms * 1e6
  local top, why, code = uv.fs_scandir(dir)
  if not top then
    out.exists = code ~= "ENOENT"
    if out.exists then out.errors[1] = tostring(why) end
    return out
  end
  local queue = {} ---@type string[]
  for name in uv.fs_scandir_next, top do
    out.count = out.count + 1
    queue[out.count] = dir .. "/" .. name
  end
  while #queue > 0 do
    if uv.hrtime() >= deadline then
      out.complete = false
      break
    end
    local file = table.remove(queue)
    local stat, err = uv.fs_lstat(file)
    if not stat then
      out.errors[#out.errors + 1] = tostring(err)
    elseif stat.type ~= "directory" then
      out.bytes = out.bytes + stat.size
    else
      local inner, inner_err = uv.fs_scandir(file)
      if inner then
        for name in uv.fs_scandir_next, inner do
          queue[#queue + 1] = file .. "/" .. name
        end
      else
        out.errors[#out.errors + 1] = tostring(inner_err)
      end
    end
  end
  return out
end

---List all backups (sorted oldest→newest).
---@return string[]
function M.list()
  local ok, files = pcall(vim.fn.glob, globbable(_dir) .. "/*", false, true)
  if not ok or not files then return {} end
  table.sort(files)
  return files
end

return M
