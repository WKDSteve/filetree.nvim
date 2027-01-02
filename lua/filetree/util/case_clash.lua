---@module 'filetree.util.case_clash'
---@brief Case-insensitive filesystem guard for the fileops features.
---@description
--- On Windows and macOS (the default APFS/HFS+ layout) `Foo` and `foo` are the
--- *same* directory entry — you cannot have both at once. Two consequences the
--- fileops features have to handle:
---
---   * A rename that only changes case (`Telemetry` → `TELEMETRY`) trips a
---     naive `isdirectory(dst) == 1` existence check, producing a bogus
---     "already exists" prompt for an operation that is in fact fine — an
---     in-place rename just re-cases the entry. `is_alias()` recognises this so
---     smart_rename / rename_batch / move can skip the prompt and rename.
---
---   * A *copy* into that same name genuinely cannot happen: the OS has no
---     second slot to put the copy in. Worse, the shared "Overwrite"
---     resolution would `delete(dst, "rf")` first — and `dst` resolves to the
---     copy's own source, so it deletes the very thing being copied.
---     `resolve()` gives the user a way out (auto-number / new name / cancel)
---     and callers must gate `conflict.replace` behind `is_alias()`.
---
---   local cc = require("filetree.util.case_clash")
---   cc.is_alias(src, dst)          -- dst is just src seen through case-folding
---   cc.resolve(src, dst, function(final_dst) ... end)

local file_id = require("filetree.util.file_id")
local uv = vim.uv or vim.loop

local M = {}

---@return boolean
function M.case_insensitive_fs()
  return vim.fn.has("win32") == 1
    or vim.fn.has("win64") == 1
    or vim.fn.has("mac") == 1
    or vim.fn.has("macunix") == 1
end

---Human-facing name of the OS whose filesystem folds case, for the prompt.
---@return string
function M.os_label()
  if vim.fn.has("mac") == 1 or vim.fn.has("macunix") == 1 then return "macOS" end
  return "Windows"
end

---@param p string
---@return string
local function norm(p)
  return (p:gsub("\\", "/"):gsub("/+$", ""))
end

---Where the directory entry `p` really is: its folder resolved, a link itself not followed.
---@param p string
---@param stat table  `fs_lstat` of `p`
---@return string
local function entry_of(p, stat)
  if stat.type ~= "link" then return norm(uv.fs_realpath(p) or p) end
  local dir, name = norm(p):match("^(.*)/([^/]*)$")
  if not dir then return norm(p) end
  return norm(uv.fs_realpath(dir ~= "" and dir or "/") or dir) .. "/" .. name
end

---The names `dir` lists, as a set; nil when it cannot be listed.
---@param dir string
---@return table<string, true>?
local function listed(dir)
  local scan = uv.fs_scandir(dir ~= "" and dir or "/")
  if not scan then return nil end
  local names = {}
  while true do
    local found = uv.fs_scandir_next(scan)
    if not found then return names end
    names[found] = true
  end
end

---`a` and `b` are the same directory entry, whichever way each is spelled. A link and the file it
---points to are two entries, and so are `README` and `readme` where the filesystem tells them
---apart: taking either pair for one would let a rename or a paste replace the other file unasked.
---@param a string
---@param b string
---@return boolean?  nil: the folder could not be listed, so it cannot be told; false in a condition.
function M.same_file(a, b)
  local sa, sb = uv.fs_lstat(a), uv.fs_lstat(b)
  if not sa or not sb or sa.type ~= sb.type then return false end
  -- 0: a filesystem without inode numbers, the paths have to do
  local numbered = sa.ino ~= 0 and sb.ino ~= 0
  if numbered and not file_id.same(sa, sb, true) then return false end
  local ea, eb = entry_of(a, sa), entry_of(b, sb)
  if ea:lower() ~= eb:lower() then return false end
  if ea == eb then return true end
  -- Two spellings. Neither a number (two names of one file, a number too large to be exact) nor the lack of one says
  -- whether the folder holds one entry or two: its listing does.
  local dir_a, name_a = ea:match("^(.*)/([^/]*)$")
  local dir_b, name_b = eb:match("^(.*)/([^/]*)$")
  if not dir_a or not dir_b then return true end
  -- the folders first: where their spelling differs, too, they can be two
  if dir_a ~= dir_b then
    local same_dir = M.same_file(dir_a, dir_b)
    if not same_dir then return same_dir end
  end
  if name_a == name_b then return true end
  local names = listed(dir_a)
  if not names then return nil end
  return not (names[name_a] and names[name_b])
end

---True when `dst` is a *different spelling* of `src` that the filesystem folds
---onto the same entry — i.e. they differ (case, usually) yet name one object.
---A rename `src` → `dst` is safe (it re-cases in place); a second entry at
---`dst` is impossible.
---@param src string
---@param dst string
---@return boolean
function M.is_alias(src, dst)
  return norm(src) ~= norm(dst) and M.same_file(src, dst) == true
end

---Ask the user how to handle a copy whose destination collides — only by
---case — with its own source on a case-insensitive filesystem. Calls
---`cb(final_dst)` with a usable path, or `cb(nil)` if they cancelled / the
---dialog was dismissed.
---@param src string
---@param dst string
---@param cb fun(final_dst: string|nil)
function M.resolve(src, dst, cb)
  local confirm_choice = require("filetree.util.confirm_choice")
  local conflict = require("filetree.util.conflict")
  local path = require("filetree.util.path")

  local d = path.slashify(dst)
  local dir = d:match("^(.*)/[^/]*$") or "."
  local base = d:match("([^/]*)$") or d
  local is_dir = vim.fn.isdirectory(src) == 1

  local msg = string.format(
    "%s can't hold two entries whose names differ only in case, so '%s' can't be created next to '%s' here.",
    M.os_label(),
    base,
    vim.fn.fnamemodify(src, ":t")
  )

  confirm_choice(msg, { "Append a number", "Enter a new name", "Cancel" }, function(choice)
    if choice == "Append a number" then
      cb(dir .. "/" .. conflict.unique_name(dir, base, {}, is_dir))
    elseif choice == "Enter a new name" then
      require("ui.kit").input({
        title = "New name: ",
        default = base,
        on_submit = function(new_name)
          if not new_name or vim.trim(new_name) == "" then
            cb(nil)
            return
          end
          cb(dir .. "/" .. path.slashify(new_name))
        end,
      })
    else
      cb(nil)
    end
  end)
end

return M
