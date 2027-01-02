---@module 'filetree.util.conflict'
---@brief Destination-collision helpers shared by the features that write a
--- path someone else may already occupy (copy_move's paste, move).
---@description
---   local conflict = require("filetree.util.conflict")
---   conflict.exists(p)                                  -- file or directory
---   conflict.replace(p, write, src)                     -- for "Overwrite"
---   conflict.replace_async(p, write, done)              -- the same, `write` answers by callback
---   conflict.landed()                                   -- what one batch wrote itself
---   conflict.remove_existing(p)                         -- delete for good
---   conflict.precheck({ p }, function(cleared) end)     -- ahead of `replace`, without holding the editor
---   conflict.unchanged(p, conflict.identity(p))         -- still what a question was about?
---   conflict.unique_name(dir, "a.txt", claimed, false)  -- for "Keep both"

-- The same retry on a Windows sharing lock as `util.mutate`, without its `FiletreeChanged` event: the
-- entry set aside is nothing a view should hear of.
local fsops = require("lib.nvim.cross.fs.mutate")
local mutate = require("filetree.util.mutate")
local release = require("filetree.util.release")

local M = {}

---Whether a path already exists as a file, a directory, or a dirent of its
---own that neither of those two checks can see: a symlink is exactly that
---when it dangles -- `filereadable`/`isdirectory` both follow it, find
---nothing at the far end, and report false, as if the link itself were not
---there either. `fs_lstat` (not `fs_stat`) looks at the dirent itself, not
---through it, so a broken link still counts as occupying `path` -- which it
---does: pasting a new file there needs it removed first, same as any other
---occupied name.
---@param path string
---@return boolean
function M.exists(path)
  if vim.fn.filereadable(path) == 1 or vim.fn.isdirectory(path) == 1 then return true end
  return (vim.uv or vim.loop).fs_lstat(path) ~= nil
end

---What lies at `path`, to be compared later: something else may take its place while a question is open.
---@param path string
---@return { type: string, dev: integer, ino: integer, birthtime: table?, size: integer?, mtime: table?, ctime: table? }?
function M.identity(path)
  local stat = (vim.uv or vim.loop).fs_lstat(path)
  if not stat then return nil end
  -- the times too: two files can read under one number (`file_id`), and this decides what is deleted for good
  local id = { type = stat.type, dev = stat.dev, ino = stat.ino, birthtime = stat.birthtime }
  if stat.type ~= "directory" then
    id.size, id.mtime, id.ctime = stat.size, stat.mtime, stat.ctime
  end
  return id
end

---Whether `path` is still what `id` saw: the same entry, a file also not written to (what happens inside a
---folder is not seen). false also when it cannot be told: nothing noted, or nothing there to look at.
---@param path string
---@param id table?  of `M.identity`
---@return boolean
function M.unchanged(path, id)
  local now = id and M.identity(path)
  return now ~= nil and vim.deep_equal(now, id)
end

---Delete an existing destination (file or directory tree) with libuv/Vim
---builtins. No shell involved. For "Overwrite" use `M.replace`.
---@param path string
---@return boolean ok
function M.remove_existing(path)
  if vim.fn.isdirectory(path) == 1 then return vim.fn.delete(path, "rf") == 0 end
  return vim.fn.delete(path) == 0
end

---What `M.precheck` found out, for the calls made while its callback runs.
---@class Filetree.Conflict.Cleared
---@field live boolean
---@field found table<string, { why: string?, id: table?, stale: boolean? }>

---The check of `mounted` for `paths` without holding the editor, ahead of a `M.replace` or `M.replace_async` of
---them: `done` gets what was found and is to do the replacing before it returns, what it hands on is void after that.
---Called once, before this returns where no large folder is among `paths`.
---@param paths string[]  What is about to be replaced.
---@param done fun(cleared: Filetree.Conflict.Cleared)
function M.precheck(paths, done)
  local xdg = require("filetree.features.fileops.trash.xdg")
  local cleared = { live = true, found = {} }
  local i, unlisten = 0, nil
  -- a loop, not a chain of calls: thousands of targets are answered at once, one after the other
  local function step()
    while true do
      i = i + 1
      local path = paths[i]
      if not path then break end
      if M.exists(path) then
        local id = M.identity(path)
        -- one folder can take long after another was looked at: what the editor changes there meanwhile counts
        unlisten = unlisten
          or xdg.listen(function(changed)
            for target, found in pairs(cleared.found) do
              if xdg.overlap(target, changed) then found.stale = true end
            end
          end)
        local answered, waiting = false, false
        xdg.mounted_async(path, function(why)
          cleared.found[path] = { why = why, id = id }
          answered = true
          if waiting then step() end
        end)
        if not answered then
          waiting = true
          return
        end
      end
    end
    if unlisten then unlisten() end
    done(cleared)
    cleared.live = false
  end
  step()
end

---Why `path` must not be deleted: what `M.precheck` found, as long as that still holds; else it is asked now.
---@param path string
---@param cleared Filetree.Conflict.Cleared?
---@return string?
function M.refusal(path, cleared)
  local found = cleared and cleared.live and cleared.found[path]
  if found then
    if found.why then return found.why end
    if found.stale then return "something in it changed while it was checked" end
    if M.unchanged(path, found.id) then return nil end
  end
  return require("filetree.features.fileops.trash.xdg").mounted(path)
end

---Why what lies at `dst` must not be replaced: the old entry is deleted recursively in the end, which goes on into
---a mounted file system. The check of the trash (`xdg.mounted`); a link is only a link.
---@param dst string
---@param cleared Filetree.Conflict.Cleared?
---@return string? err
local function mounted(dst, cleared)
  local why = M.refusal(dst, cleared)
  if why then return "what is there is not replaced, " .. why end
end

---Put something in the place of the existing `dst` -- the "Overwrite" resolution. The old entry is
---set aside under a name beside it and only deleted once `write` succeeded. When `write` fails (the
---source is gone or unreadable, the disk is full, a lock) it comes back, and what `write` left half
---done is removed: "Overwrite" agreed to a replacement, not to losing the file. What lies at `dst`
---after a failure is only removed while `src` is still there: with the source gone it may be the one
---copy left, and then both versions stay. A `dst` with something mounted in it is refused before anything is done.
---@param dst string  exists (`M.exists`)
---@param write fun(): boolean?, string?  copy or move onto `dst`; may raise
---@param src string  what `write` copies or moves
---@param cleared Filetree.Conflict.Cleared?  of `M.precheck`
---@return boolean ok
---@return string? err
function M.replace(dst, write, src, cleared)
  local refused = mounted(dst, cleared)
  if refused then return false, refused end
  local aside = ("%s.replaced-%d-%d"):format(dst, vim.uv.os_getpid(), vim.uv.hrtime())
  local resumes = {}
  local freed, why = fsops.rename_file(dst, aside, {
    on_retry = function()
      local _, resume = release.path(dst)
      resumes[#resumes + 1] = resume
    end,
  })
  local ok, err = false, nil
  if not freed then
    err = "could not clear the existing target: " .. tostring(why)
  else
    local ran, res, reason = pcall(write)
    ok = ran and res == true
    if not ok then err = tostring(ran and reason or res) end
  end
  if ok then
    if not M.remove_existing(aside) then
      local notify = require("filetree.util.notify").create("[filetree]")
      notify.warn("Replaced, but the old version could not be deleted: " .. aside)
    end
  elseif freed then
    local only_copy = M.exists(dst) and not M.exists(src)
    if M.exists(dst) and not only_copy then M.remove_existing(dst) end
    local back = false
    local back_err = "the source is gone, what was written stays" ---@type string?
    if not only_copy then
      back, back_err = fsops.rename_file(aside, dst)
    end
    if not back then
      err = ("%s; the old version is at %s (%s)"):format(err, aside, tostring(back_err))
    elseif vim.startswith(err or "", mutate.SOURCE_STAYS) then
      -- the copy is gone again, so "copied" would be wrong by now
      err = "nothing was moved, the source could not be removed and the target is as it was: "
        .. src
    end
  end
  for _, resume in ipairs(resumes) do
    resume()
  end
  return ok, err
end

---`M.replace` for a `write` that answers later (a program in the background). More careful in one point: what
---lies at `dst` after a failure is never removed, `write` alone knows what it is; both versions stay then, and
---the message says where the old one is. Neither is a success believed that left nothing at `dst`.
---@param dst string
---@param write fun(cb: fun(ok: boolean, err: string?))  puts something at `dst`; may raise before it answers
---@param done fun(ok: boolean, err: string?)  called once
---@param cleared Filetree.Conflict.Cleared?  of `M.precheck`
function M.replace_async(dst, write, done, cleared)
  if not M.exists(dst) then return write(done) end
  local refused = mounted(dst, cleared)
  if refused then return done(false, refused) end
  local aside = ("%s.replaced-%d-%d"):format(dst, vim.uv.os_getpid(), vim.uv.hrtime())
  local resumes = {}
  local freed, why = fsops.rename_file(dst, aside, {
    on_retry = function()
      local _, resume = release.path(dst)
      resumes[#resumes + 1] = resume
    end,
  })
  local settled = false
  local function settle(ok, err)
    if settled then return end
    settled = true
    if freed then
      local there = M.exists(dst)
      if ok and there then
        if not M.remove_existing(aside) then
          local notify = require("filetree.util.notify").create("[filetree]")
          notify.warn("Replaced, but the old version could not be deleted: " .. aside)
        end
      else
        if ok then
          ok, err = false, "nothing arrived at " .. dst
        end
        local back = false
        local back_err = "something else lies there now" ---@type string?
        if not there then
          back, back_err = fsops.rename_file(aside, dst)
        end
        if not back then
          err = ("%s; the old version is at %s (%s)"):format(
            tostring(err),
            aside,
            tostring(back_err)
          )
        end
      end
    end
    for _, resume in ipairs(resumes) do
      resume()
    end
    done(ok, err)
  end
  if not freed then return settle(false, "could not clear the place: " .. tostring(why)) end
  local ran, raised = pcall(write, settle)
  if not ran then settle(false, tostring(raised)) end
end

---The targets one batch wrote itself. "Overwrite" was asked about what lay there before the batch, not
---about an item it put there a moment ago. `README` and `readme` from two folders are one target
---where the filesystem folds case, and two where it does not.
---@return { add: fun(p: string), has: fun(p: string): boolean }
function M.landed()
  local by_name = {} ---@type table<string, string[]>
  local same_file = require("filetree.util.case_clash").same_file
  return {
    add = function(p)
      local key = vim.fn.tolower(p)
      by_name[key] = by_name[key] or {}
      table.insert(by_name[key], p)
    end,
    has = function(p)
      for _, other in ipairs(by_name[vim.fn.tolower(p)] or {}) do
        -- nil: it cannot be told, and then this target counts as written: nothing is replaced unasked
        if other == p or same_file(other, p) ~= false then return true end
      end
      return false
    end,
  }
end

---First `name (N).ext` that collides with neither an existing path in `dir`
---nor a name already handed out earlier in the same batch (`claimed`).
---Directories don't get extension-splitting — a directory name has no
---extension to preserve.
---@param dir string
---@param name string
---@param claimed table<string, true>
---@param is_dir boolean
---@return string
function M.unique_name(dir, name, claimed, is_dir)
  local base, ext
  if not is_dir then
    base, ext = name:match("^(.*)(%.[^./\\]+)$")
  end
  if not base or base == "" then
    base, ext = name, ""
  end
  local candidate
  local n = 2
  repeat
    candidate = string.format("%s (%d)%s", base, n, ext)
    n = n + 1
  until not claimed[candidate] and not M.exists(dir .. "/" .. candidate)
  claimed[candidate] = true
  return candidate
end

return M
