---@module 'filetree.features.fileops.trash.undo'
---@brief In-session trash history and restore support.
---
--- A delete is not only the file: when it had incoming references, `trash`
--- rewrites those to the provider's broken-link marker (`REF!`) right after
--- the file is gone. Undoing the delete therefore has to undo both halves, so
--- each history entry can carry the refs undo token of its own rewrite
--- (`M.attach_refs`), which `M.restore` reverts once the file is back.
---
--- A document and the assets deleted along with it in one dialog are one delete: their entries share a
--- `group` (`M.new_group`), and one `U` brings back what is left of it, the document first.

local file_id = require("filetree.util.file_id")
local notify = require("filetree.util.notify").create("[filetree.trash.undo]")
local confirm_choice = require("filetree.util.confirm_choice")
local platform = require("filetree.util.platform")
local recycle = require("filetree.features.fileops.trash.recycle")
local conflict = require("filetree.util.conflict")
local path_util = require("filetree.util.path")
local ui_confirm = require("filetree.util.confirm")
local watchers = require("filetree.util.release")
local fsops = require("lib.nvim.cross.fs.mutate")

local kit = require("ui.kit")
local one_line = require("filetree.util.one_line")
local M = {}

---How many trashed items stay undoable (`trim`).
---
---A preference, not a safety limit: the history is a small JSON file, and
---"how far back do I want to reach" is the user's call. `features.trash.
---max_history`; 0 keeps everything.
---@return integer
local function max_history()
  local ok, ft = pcall(require, "filetree.config")
  if not ok or not ft.get then return 50 end
  local cfg = (ft.get().features or {}).trash or {}
  local n = cfg.max_history
  if type(n) ~= "number" or n < 0 then return 50 end
  return n
end

---@class TrashEntry
---@field original_path string   Where the file/dir was before trashing.
---@field name          string   Filename only.
---@field trashed_at    string   Timestamp string.
---@field platform      string   "windows"|"wsl"|"mac"|"linux"
---@field since         integer? Epoch second the delete was started (`M.before`).
---@field till          integer? Epoch second it was reported done.
---@field dev           integer? Device of the item before the delete.
---@field ino           integer? Its inode: a move within a file system keeps it.
---@field kind          string?  "file"|"directory"|"link", before the delete.
---@field size          integer? Its size then.
---@field mtime         { sec: integer, nsec: integer }?  When it was written last: a move to a trash keeps that.
---@field birthtime     { sec: integer, nsec: integer }?  When it was made (`filetree.util.file_id`).
---@field real_parent   string?  Its folder with every link resolved, before the delete.
---@field made_folder   string?  The folder the last restore had to make again for it.
---@field refs_undo_id  integer? Undo token of the `REF!` rewrite this delete triggered (see `M.attach_refs`).
---@field refs_count    integer? How many references that rewrite touched.
---@field group         integer? Shared by the items deleted together (a document and its assets).
---@field role          "primary"|"asset"|nil  What the item was in its group.

---@class Filetree.TrashUndo.Tag
---@field group integer
---@field role "primary"|"asset"

---@type TrashEntry[]
local _history = {}

---Paths whose incoming-reference rewrite is currently in flight, from the
---moment `M.mark_refs_pending` runs until the matching `M.attach_refs` call
---(however long that takes -- `refs.apply.run` chunks a rewrite spanning
---more than a handful of files across several event-loop ticks). Exists
---solely so `M.attach_refs`/`restore_refs` can tell "this path legitimately
---never had refs to attach" (permanent/dry-run deletes, which never call
---`mark_refs_pending` at all) apart from "the rewrite is still running, and
---the history entry it would have attached to might be gone by the time it
---finishes" -- see both functions below.
---@type table<string, true>
local _pending = {}

---@class Filetree.TrashUndo.Before
---@field since integer
---@field dev integer?
---@field ino integer?
---@field real_parent string?
---@field kind string?
---@field size integer?
---@field mtime { sec: integer, nsec: integer }?
---@field birthtime { sec: integer, nsec: integer }?

local _last_group = 0
---Per group, what of it was deleted for good: there is no entry for that, the restore of the rest names it.
---@type table<integer, string[]>
local _lost = {}
---The groups a restore has started on: nothing more of them is to be deleted.
---@type table<integer, true?>
local _taken_back = {}

---A new id for items that are deleted together.
---@return integer
function M.new_group()
  _last_group = _last_group + 1
  return _last_group
end

---@param group integer
---@param path string  Deleted for good as part of `group`.
function M.note_lost(group, path)
  _lost[group] = _lost[group] or {}
  table.insert(_lost[group], path)
end

---Whether `U` has started to bring `group` back.
---@param group integer
---@return boolean
function M.taken_back(group)
  return _taken_back[group] == true
end

---What can only be known before an item goes to the trash, for `M.record`: when that began, and which file it is.
---The restore needs it to tell the item from others of its name.
---@param path string
---@return Filetree.TrashUndo.Before
function M.before(path)
  local uv = vim.uv or vim.loop
  local stat = uv.fs_lstat(path)
  local real_parent = uv.fs_realpath(vim.fs.dirname((path:gsub("(.)[/\\]+$", "%1"))))
  return {
    since = os.time(),
    dev = stat and stat.dev,
    ino = stat and stat.ino,
    real_parent = real_parent,
    kind = stat and stat.type,
    size = stat and stat.size,
    mtime = stat and stat.mtime,
    birthtime = stat and stat.birthtime,
  }
end

---@param original_path string
---@param before Filetree.TrashUndo.Before?
---@return TrashEntry
local function new_entry(original_path, before)
  return {
    original_path = original_path,
    name = vim.fn.fnamemodify(original_path, ":t"),
    trashed_at = os.date("%Y-%m-%d %H:%M:%S"),
    platform = platform.current(),
    since = before and before.since,
    till = os.time(),
    dev = before and before.dev,
    ino = before and before.ino,
    real_parent = before and before.real_parent,
    kind = before and before.kind,
    size = before and before.size,
    mtime = before and before.mtime,
    birthtime = before and before.birthtime,
  }
end

---Take `entry` off the history. By identity: a delete while a restore ran may have put a newer one in front.
---@param entry TrashEntry
local function forget(entry)
  for i, e in ipairs(_history) do
    if e == entry then
      table.remove(_history, i)
      return
    end
  end
end

---Drop the oldest deletes until `max_history` is met. A group leaves as a whole, and the one of the newest
---entry stays even when it alone is larger than that.
local function trim()
  local cap = max_history()
  while cap > 0 and #_history > cap do
    local newest = _history[1]
    local oldest
    for i = #_history, 2, -1 do
      if not (newest.group and _history[i].group == newest.group) then
        oldest = i
        break
      end
    end
    if not oldest then return end
    local group = _history[oldest].group
    if group then
      for i = #_history, 1, -1 do
        if _history[i].group == group then table.remove(_history, i) end
      end
      _lost[group] = nil
    else
      table.remove(_history, oldest)
    end
  end
end

---Entries whose last restore ran into trouble that is not the entry's own (a program that did not start, did
---not finish or was stopped): what became of it is not known for sure, so `U` does not go on past them.
---@type table<TrashEntry, true?>
local _troubled = setmetatable({}, { __mode = "k" })

---The entries of `group` in the order to bring them back: the document first, then its assets as they went.
---@param group integer
---@return TrashEntry[]
local function members_of(group)
  local out = {}
  for i = #_history, 1, -1 do
    local e = _history[i]
    if e.group == group then table.insert(out, e.role == "primary" and 1 or #out + 1, e) end
  end
  return out
end

---Record a successful trash operation.
---@param original_path string
---@param before Filetree.TrashUndo.Before?  `M.before(original_path)`, taken before the delete.
---@param tag Filetree.TrashUndo.Tag?  When it was deleted together with other items.
function M.record(original_path, before, tag)
  local entry = new_entry(original_path, before)
  if tag then
    entry.group, entry.role = tag.group, tag.role
  end
  table.insert(_history, 1, entry)
  trim()
end

---Mark that `original_path`'s incoming-reference rewrite has started, so a
---later `M.attach_refs` call for the same path can tell a genuine "nothing to
---attach to" (permanent/dry-run deletes, which never call this at all) apart
---from the race described on `M.attach_refs`.
---
---Call this BEFORE kicking off the (possibly multi-tick) rewrite, not after:
---the point is to have already recorded "a rewrite for this path is in
---flight" before there is any window for `U` to race it.
---@param original_path string
function M.mark_refs_pending(original_path)
  _pending[original_path] = true
end

---Link the reference rewrite a delete triggered to that delete's history
---entry, so restoring the file also puts the `REF!` markers back.
---
---A separate call rather than an argument to `M.record`, because of the order
---the two happen in: the file is trashed first and only *then* are the now
---dangling references rewritten (a cleanup that must not run ahead of a trash
---that might still fail), so the token does not exist yet when the entry is
---recorded.
---
---Matches the newest entry for `original_path` rather than blindly taking
---`_history[1]`: the cascade may trash orphaned assets right after, and a
---mis-attached token would revert one delete's refs while restoring another's
---file. No matching entry is usually just "permanent delete, history
---trimmed" and a silent no-op -- but it can also mean `U` restored (and
---removed) the entry before this rewrite finished, above `APPLY_CHUNK_SIZE`
---files: `refs.apply.run` yields between chunks, and nothing gates `U` while
---one is in flight, so the two can race. `_pending` (set by
---`M.mark_refs_pending` before the rewrite started) is what tells the two
---cases apart: only warn when the entry really did exist and really did get
---pulled out from under this call, not for the ordinary permanent-delete
---case where no entry was ever going to be there.
---
---Always call this once the rewrite settles, even when `refs_undo_id` is nil
---(nothing was actually rewritten -- every line had changed since the scan):
---it is what clears the pending mark either way, so that case doesn't leave
---`original_path` stuck "pending" forever.
---@param original_path string
---@param refs_undo_id integer?
---@param refs_count integer?
function M.attach_refs(original_path, refs_undo_id, refs_count)
  local was_pending = _pending[original_path]
  _pending[original_path] = nil
  if not refs_undo_id then return end

  for _, entry in ipairs(_history) do
    if entry.original_path == original_path then
      entry.refs_undo_id = refs_undo_id
      entry.refs_count = refs_count
      return
    end
  end

  if was_pending then
    -- the rewrite finished after the file was restored: ask whether those references go back too (No first)
    M.ask(
      string.format(
        "%d reference(s) for the now-restored delete finished updating after the restore. Revert them too?",
        refs_count or 0
      ),
      "revert them",
      function(accepted)
        if accepted then M.revert_refs(refs_undo_id, refs_count) end
      end
    )
  end
end

---Seam for the question (`nil`: `lib.nvim.ui.dialog.ask`); specs replace it.
---@type (fun(question: string, yes_label: string, cb: fun(accepted: boolean)))|nil
M.confirm = nil

---How long a question that waits for an open dialog waits at most (then it is declined).
M.MAX_WAIT_MS = 10 * 60 * 1000

---A question from a background callback (here: a rewrite that finishes some time after the restore): it waits
---behind the dialog the person is answering instead of replacing it. "No" is the first button and the default.
---@param question string
---@param yes_label string
---@param cb fun(accepted: boolean)
function M.ask(question, yes_label, cb)
  if M.confirm then return M.confirm(question, yes_label, cb) end
  local yes = "Yes, " .. yes_label
  local answered = false
  local function answer(accepted)
    if answered then return end
    answered = true
    if not accepted then
      vim.notify(
        "[filetree.trash] the references stay marked (:Filetree refs undo reverts them)",
        vim.log.levels.INFO
      )
    end
    cb(accepted)
  end
  local shown = pcall(require("lib.nvim.ui.dialog").yesno, question, yes_label, answer, {
    unprompted = true,
    max_wait_ms = M.MAX_WAIT_MS,
  })
  if shown or answered then return end
  -- the dialog raised: the caller (the end of a delete) must still be told, so ask natively
  vim.ui.select(
    { "No", yes },
    { prompt = question },
    function(choice) -- native-prompt: the dialog raised, the delete must still be told
      answer(choice == yes)
    end
  )
end

---Return the full trash history (newest first).
---@return TrashEntry[]
function M.history()
  return vim.deepcopy(_history)
end

---@return TrashEntry?
function M.last()
  return _history[1]
end

-- ── The folder it goes back to ───────────────────────────────────────────────

---`path` as two spellings of one folder are compared: without a separator at its end, which leaves the root "".
---@param path string
---@return string
local function comparable(path)
  path = vim.fs.normalize(path, { expand_env = false }):gsub("/+$", "")
  return vim.fn.has("win32") == 1 and path:lower() or path
end

---What is left of the way back to the entry's item. `missing` are the folders that are gone, outermost first;
---`problem` says why it must not be taken: a part of it is a file now, or it does not lead to the same folder as
---when the item was deleted.
---@param entry TrashEntry
---@return string? problem
---@return string[] missing
local function way_back(entry)
  local uv = vim.uv or vim.loop
  local dir = vim.fs.dirname((entry.original_path:gsub("(.)[/\\]+$", "%1")))
  local missing = {} ---@type string[]
  local stat
  while true do
    local found, _, code = uv.fs_lstat(dir)
    if found then
      stat = found
      break
    end
    local up = vim.fs.dirname(dir)
    -- anything else (no permission, a loop): the restore itself says what is wrong
    if (code ~= "ENOENT" and code ~= "ENOTDIR") or up == dir then return nil, {} end
    table.insert(missing, 1, dir)
    dir = up
  end
  if stat.type ~= "directory" and stat.type ~= "link" then
    return dir .. " is a file now", missing
  end
  local real = uv.fs_realpath(dir)
  local target = real and uv.fs_stat(real)
  if not real or not target or target.type ~= "directory" then
    return dir .. " is a symbolic link that leads to no folder now", missing
  end
  -- a link that is new on the way, or one that is gone from it (also: a short name, another spelling)
  local function elsewhere(then_, now)
    return ("the way back is not the same as at the delete: the folder was %s then and would be %s now. "):format(
      path_util.slashify(then_),
      path_util.slashify(now)
    ) .. "The item stays in the trash"
  end
  if entry.real_parent then
    local would_be = { (real:gsub("[/\\]+$", "")) }
    for _, folder in ipairs(missing) do
      would_be[#would_be + 1] = vim.fs.basename(folder)
    end
    local now = table.concat(would_be, "/")
    if comparable(now) ~= comparable(entry.real_parent) then
      return elsewhere(entry.real_parent, now), missing
    end
  elseif stat.type == "link" and #missing > 0 then
    return elsewhere(vim.fs.dirname(entry.original_path), real), missing
  end
  return nil, missing
end

---Make the folders, outermost first. `undo_it` takes away again what was made, as far as it is still empty.
---@param folders string[]
---@return string? why
---@return fun() undo_it
local function make_folders(folders)
  local uv = vim.uv or vim.loop
  local made = {} ---@type string[]
  local function undo_it()
    for i = #made, 1, -1 do
      uv.fs_rmdir(made[i])
    end
  end
  for _, folder in ipairs(folders) do
    local ok, why = uv.fs_mkdir(folder, 511) -- 0777, less the umask
    if not ok then
      undo_it()
      return "cannot make the folder again: " .. tostring(why), undo_it
    end
    made[#made + 1] = folder
  end
  return nil, undo_it
end

-- ── Platform restore ──────────────────────────────────────────────────────────

---How far (s) the time a trash noted may lie outside the delete's own start and end.
local TIME_SLACK_S = 2

---The time the entry's item was deleted in, as `since, till`; nil for what the entry does not know.
---@param entry TrashEntry
---@return integer? since
---@return integer? till
local function window(entry)
  return entry.since and entry.since - TIME_SLACK_S, entry.till and entry.till + TIME_SLACK_S
end

---The spellings a trash may have noted for `path`: as it was given, and with its folder resolved (a link, a
---junction, a short 8.3 name). Both name the same place.
---@param path string
---@return string[]
local function spellings(path)
  if #path > 1 then path = (path:gsub("[/\\]+$", "")) end
  local out = { path }
  local parent = (vim.uv or vim.loop).fs_realpath(vim.fn.fnamemodify(path, ":h"))
  if parent then
    local real = (parent:gsub("[/\\]+$", "")) .. "/" .. vim.fn.fnamemodify(path, ":t")
    if real ~= path then out[#out + 1] = real end
  end
  return out
end

---Whether `file`, an item in a trash, is what the entry's delete took there. Its path and the time of the delete do
---not say that: the same path deleted twice within a moment has two records, and with the newer item gone the older one
---would be taken for it. A move within a file system keeps device and inode. On another device the item was copied
---there, which keeps the time it was written last, and a file its size.
---@param file string
---@param entry TrashEntry
---@return boolean
local function same_item(file, entry)
  local stat = (vim.uv or vim.loop).fs_lstat(file)
  if not stat or stat.type ~= entry.kind then return false end
  if stat.dev == entry.dev then return file_id.same(stat, entry) end
  if not entry.mtime or stat.mtime.sec ~= entry.mtime.sec then return false end
  return stat.type ~= "file" or stat.size == entry.size
end

---The entry's item as `restore_windows` checks it: its size (a file only) and its last write as a FILETIME, both as
---text, "-1" for what is not to be compared. PowerShell cannot ask for an inode without more ado, so the two that a
---move into the Recycle Bin keeps have to do.
---@param entry TrashEntry
---@return string size
---@return string written
local function noted(entry)
  local mtime = entry.mtime
  if not mtime then return "-1", "-1" end
  local size = entry.kind == "file" and entry.size and ("%d"):format(entry.size) or "-1"
  return size, ("%d%07d"):format(mtime.sec + 11644473600, math.floor(mtime.nsec / 100))
end

-- The Recycle Bin's "restore" context-menu verb is a *localized caption*, not
-- a stable canonical name -- InvokeVerb('restore') silently matches nothing
-- (and calls nothing) on any non-English Windows install (e.g. German
-- "Wiederherstellen"), yet the PowerShell script still exits 0 since no
-- terminating error was raised. That made restore_last() report success and
-- drop the history entry despite never actually restoring anything.
--
-- A hardcoded list of translated captions (an earlier version of this fix)
-- only trades "broken on every non-English install" for "broken on every
-- install whose language isn't in the list" -- Windows ships 100+ language
-- packs, and no fixed list ever covers them all.
--
-- The actual fix avoids verb captions entirely: a "restore" is just moving
-- the item's real backing file (Namespace(0xa) is a genuine filesystem
-- folder, so FolderItem.Path is the real, physical "$R…" path inside
-- `$Recycle.Bin\<SID>\`) back to its original location -- a plain
-- Move-Item, which has no locale dependence at all since it never touches a
-- menu/verb of any kind. The verb-caption approach is kept as a last-resort
-- fallback only if the direct move itself fails for some reason.
--
-- Which item it is comes from the record Windows keeps beside each one: "$I…"
-- next to "$R…" holds the full original path and the time of the delete. Not
-- from what the shell shows: System.Recycle.DeletedFrom is only the FOLDER an
-- item came from, and its Name lacks the extension where Explorer hides those.
-- (An earlier version compared DeletedFrom with the full path, which never
-- matched, and then took the first item of that name: a file of another
-- folder.) An item without such a match is not touched; of several from the
-- same place the one deleted last wins, within the time of this delete, of those with the size and the time of last
-- write that were noted before it (`noted`): an older delete of the path is not taken for a newer one that is gone.
--
-- The record: int64 version, int64 size, int64 FILETIME, then the path in
-- UTF-16 -- version 1 (Vista to 8.1) as 260 fixed characters, version 2 as an
-- int32 length and that many.
-- Exit codes: 0 = restored, 1 = item not found in bin, 2 = found but neither
-- the move nor the verb fallback worked, 3 = target path already exists
-- (refused, to avoid silently overwriting something now there), 4 = only other
-- versions of the path are in the bin.
local RESTORE_VERB_PATTERN =
  [[^(Restore|Wiederherstellen|Restaurer|Restaurar|Ripristina|Herstellen|Gjenopprett|Återställ|Palauta)$]]

---An epoch second as a FILETIME literal (100 ns since 1601). As text: the number has more digits than a double.
---@param epoch integer?
---@param default string
---@return string
local function filetime(epoch, default)
  return epoch and ("%d0000000"):format(epoch + 11644473600) or default
end

---@param entry TrashEntry
---@param original_path string  Where it was, as Windows writes it.
---@param paths string[]  Its spellings (`spellings`).
---@param since integer?
---@param till integer?
---@param done fun(ok: boolean, err: string?, troubled: boolean?)
local function restore_windows(entry, original_path, paths, since, till, done)
  -- PowerShell single-quoted strings escape an embedded quote by doubling it
  -- ('' not \'), and so are U+2018..U+201B (see lib.nvim.cross.powershell).
  local ps_escape = require("lib.nvim.cross.powershell").escape_single
  local function quoted(path)
    return "'" .. ps_escape((path:gsub("/", "\\"))) .. "'"
  end

  -- Passed as a single argv element (not a shell command line), so the
  -- outer OS shell never re-parses/re-quotes it.
  local size, written = noted(entry)
  local script = string.format(
    [[$want = @(%s); $since = [long]%s; $till = [long]%s; ]]
      .. [[$size = [long]%s; $written = [long]%s; $other = $false; ]]
      .. [[function Test-Same($p) { if ($written -lt 0) { return $true }; try { ]]
      .. [[  if ([Math]::Abs([IO.File]::GetLastWriteTimeUtc($p).ToFileTimeUtc() - $written) -gt 10000) { return $false }; ]]
      .. [[  return ($size -lt 0 -or ([IO.FileInfo]$p).Length -eq $size) } catch { return $false } }; ]]
      .. [[$sh = New-Object -ComObject Shell.Application; ]]
      .. [[$bin = $sh.Namespace(0xa); ]]
      .. [[$target = $null; $targetAt = [long]-1; ]]
      .. [[foreach ($item in $bin.Items()) { ]]
      .. [[  try { ]]
      .. [[    $leaf = Split-Path -Leaf $item.Path; ]]
      .. [[    if (-not $leaf.StartsWith('$R')) { continue }; ]]
      .. [[    $b = [IO.File]::ReadAllBytes((Join-Path (Split-Path -Parent $item.Path) ('$I' + $leaf.Substring(2)))); ]]
      .. [[    $ver = [BitConverter]::ToInt64($b, 0); $at = [BitConverter]::ToInt64($b, 16); ]]
      .. [[    if ($ver -eq 2) { $from = [Text.Encoding]::Unicode.GetString($b, 28, 2 * [BitConverter]::ToInt32($b, 24)) } ]]
      .. [[    elseif ($ver -eq 1) { $from = [Text.Encoding]::Unicode.GetString($b, 24, 520) } ]]
      .. [[    else { continue } ]]
      .. [[  } catch { continue }; ]]
      .. [[  $end = $from.IndexOf([char]0); if ($end -ge 0) { $from = $from.Substring(0, $end) }; ]]
      .. [[  if ($at -lt $since -or $at -gt $till -or $at -le $targetAt) { continue }; ]]
      .. [[  foreach ($w in $want) { ]]
      .. [[    if ([string]::Equals($from, $w, [StringComparison]::OrdinalIgnoreCase)) { if (Test-Same $item.Path) { $target = $item; $targetAt = $at } else { $other = $true }; break } ]]
      .. [[  } ]]
      .. [[}; ]]
      .. [[if (-not $target) { if ($other) { exit 4 }; exit 1 }; ]]
      .. [[$dst = %s; ]]
      .. [[if (Test-Path -LiteralPath $dst) { exit 3 }; ]]
      .. [[$moved = $false; ]]
      .. [[try { ]]
      .. [[  $src = $target.Path; ]]
      .. [[  $dstDir = Split-Path -Parent $dst; ]]
      .. [[  if ($dstDir -and -not (Test-Path -LiteralPath $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }; ]]
      .. [[  Move-Item -LiteralPath $src -Destination $dst -Force -ErrorAction Stop; ]]
      .. [[  $moved = $true ]]
      .. [[} catch { $moved = $false }; ]]
      .. [[if (-not $moved) { ]]
      .. [[  $verb = $target.Verbs() | Where-Object { ($_.Name -replace '&','') -match '%s' } | Select-Object -First 1; ]]
      .. [[  if ($verb) { $verb.DoIt(); $moved = (Test-Path -LiteralPath $dst) } ]]
      .. [[}; ]]
      .. [[if ($moved) { exit 0 } else { exit 2 }]],
    table.concat(vim.tbl_map(quoted, paths), ","),
    filetime(since, "0"),
    filetime(till, "9223372036854775807"),
    size,
    written,
    quoted(original_path),
    RESTORE_VERB_PATTERN
  )
  M._run({
    -- A trash made in WSL is restored from there too, where only `powershell.exe` is on PATH.
    require("filetree.util.platform").powershell_exe(),
    "-NoProfile",
    "-NonInteractive",
    "-Command",
    script,
  }, function(ok, out, code)
    if ok then return done(true, nil) end
    -- The script writes nothing of its own, so its exit code is the answer.
    if code == 1 then
      return done(
        false,
        "Item not found in Recycle Bin: nothing there came from "
          .. original_path
          .. " with this delete (already restored, or the bin was emptied?). Nothing was moved"
      )
    end
    if code == 2 then
      return done(
        false,
        "Found the item, but could not move it back (and no restore verb matched either) -- restore it manually from the Recycle Bin"
      )
    end
    if code == 3 then
      return done(false, "A file already exists at the original location -- not overwriting it")
    end
    if code == 4 then
      return done(
        false,
        "The Recycle Bin has an item from "
          .. original_path
          .. ", but not the one of this delete (another version of it). Nothing was moved, it stays in the bin"
      )
    end
    local why = vim.trim(out or "")
    if why == "" then why = "exit code " .. tostring(code) end
    done(false, "PowerShell restore failed: " .. why, true)
  end)
end

---The item of a delete in the macOS trash. Finder keeps where an item came from in a private format and renames an
---item whose name is taken, so neither the name nor a record tells which one it is. The file itself does: a move
---within a volume keeps its inode, noted before the delete (`M.before`).
---@param entry TrashEntry
---@return string? file
local function find_mac(entry)
  if not entry.ino or not entry.dev then return nil end
  local uv = vim.uv or vim.loop
  local dir = vim.env.HOME .. "/.Trash"
  local function is_it(file)
    local stat = uv.fs_lstat(file)
    return stat ~= nil and file_id.same(stat, entry)
  end
  -- by its own name first: that needs no listing, which macOS may refuse for this folder
  local same = dir .. "/" .. vim.fn.fnamemodify(entry.original_path, ":t")
  if is_it(same) then return same end
  for name in path_util.entries(dir) do
    if is_it(dir .. "/" .. name) then return dir .. "/" .. name end
  end
  return nil
end

---@param entry TrashEntry
---@param done fun(ok: boolean, err: string?, troubled: boolean?)
local function restore_linux_mac(entry, done)
  local uv = vim.uv or vim.loop
  local original_path = entry.original_path
  -- Never move a trashed item over something that now stands at its old place.
  if uv.fs_lstat(original_path) then
    return done(false, "Could not restore — something already exists at " .. original_path)
  end

  -- The home trash by its records: gio, trash-put and the built-in XDG trash all write them.
  local since, till = window(entry)
  local xdg = require("filetree.features.fileops.trash.xdg")
  local places = spellings(original_path)
  local item = xdg.find(places, since, till, function(file)
    return same_item(file, entry)
  end)
  local trashed = item and item.file
  if not trashed and vim.fn.has("mac") == 1 then trashed = find_mac(entry) end
  if not trashed then
    if xdg.find(places, since, till) then
      return done(
        false,
        "Could not restore — the trash has an item from "
          .. original_path
          .. ", but it is not known to be the one of this delete (it may be another version of it). "
          .. "Nothing was moved, it stays in the trash"
      )
    end
    return done(
      false,
      "Could not restore — nothing in the trash is known to be "
        .. original_path
        .. " from this delete. Nothing was moved; use your file manager's trash to restore manually"
    )
  end

  ---Whether a program's exit code says it did not start, did not finish or was stopped.
  ---@param code integer?
  ---@return boolean
  local function interrupted(code)
    code = code or 1
    return code < 0 or code == 124 or code > 128
  end
  local gio_interrupted = false

  -- macOS: the item is moved back and its record goes with it.
  local function by_mv()
    M._run({ "mv", trashed, original_path }, function(ok, out, code)
      if not ok then
        local why = vim.trim(out or "")
        return done(
          false,
          "Could not restore — " .. (why ~= "" and why or "mv failed"),
          interrupted(code)
        )
      end
      if item then pcall(vim.fn.delete, item.info) end
      done(true, nil)
    end)
  end

  -- Linux, and WSL's Linux side: one rename, which brings the item back whole or not at all. `mv` would copy and
  -- then remove where the old place is on another file system by now, and a failure in the middle of that leaves
  -- a part in either. macOS keeps `mv`.
  local function by_rename()
    local ok, err, code
    -- a rename replaces a file that is there: asked again right before it, `gio` may have taken a while
    if uv.fs_lstat(original_path) then
      err = "something already exists at " .. original_path
    else
      ok, err, code = uv.fs_rename(trashed, original_path)
    end
    if code == "EXDEV" then
      err = "its old place is on another file system than the trash; it stays in the trash"
    end
    if ok and item then pcall(vim.fn.delete, item.info) end
    vim.schedule(function()
      done(
        ok == true,
        not ok and ("Could not restore — " .. tostring(err)) or nil,
        -- `gio` cut short may have moved the item: then the rename finds nothing, and that says little
        gio_interrupted
      )
    end)
  end
  local move_back = entry.platform == "mac" and by_mv or by_rename

  -- gio restore by the trash:// URI (Linux only), which names the item as it is called in the trash
  if item and vim.fn.executable("gio") == 1 then
    local encoded = item.stem:gsub("[^%w%-%._~]", function(c)
      return string.format("%%%02X", c:byte())
    end)
    M._run({ "gio", "trash", "--restore", "trash:///" .. encoded }, function(ok, _, code)
      if ok then return done(true, nil) end
      gio_interrupted = interrupted(code)
      move_back()
    end)
    return
  end
  move_back()
end

---`restored` is given for a group (the items that came back, also when `ok` is false for the others).
---@alias Filetree.TrashUndo.Done fun(ok: boolean, err: string?, entry: TrashEntry?, restored: TrashEntry[]?)

---Restores waiting for the one in flight: `U` pressed again while PowerShell still runs. Each is a
---function that starts its restore; they run one after the other, in the order they were asked for.
---@type (fun(next: fun()))[]
local _queue = {}
---Whether a restore is running right now.
local _busy = false

---Run the next queued restore, if any and none is running.
local function pump()
  if _busy then return end
  local job = table.remove(_queue, 1)
  if not job then return end
  _busy = true
  local released = false
  local function release()
    if released then return end
    released = true
    _busy = false
    pump()
  end
  -- a job that raises before it answers must not stall every `U` after it
  local ok, err = pcall(job, release)
  if not ok then
    notify.error("Restore failed: " .. tostring(err))
    release()
  end
end

---Hand `cb` its answer without letting a raising caller take the queue down with it.
---@param cb Filetree.TrashUndo.Done?
local function answer(cb, ok, err, entry, restored)
  if not cb then return end
  local fine, raised = pcall(cb, ok, err, entry, restored)
  if not fine then notify.error("after the restore: " .. tostring(raised)) end
end

---Whether what a restore replaces is deleted for good: whoever set `mode = "permanent"` has no use for a trash.
---@return boolean
local function permanent()
  local ok, ft = pcall(require, "filetree.config")
  local cfg = ok and ft.get and (ft.get().features or {}).trash or {}
  return cfg.mode == "permanent"
end

---Something lies where the entry's item was: ask whether the item from the trash is to replace it. "No" is
---focused; a dismissed dialog is a "No", and so is a Neovim without a UI, where nobody could answer.
---With an entry before it there is a third answer: leave this one and go on with that.
---@param entry TrashEntry
---@param older TrashEntry?  The one "Skip" goes on with.
---@param cb fun(accepted: boolean, skip: boolean?)
---@param late boolean  It had to wait for the restore before it: other keys are being pressed by now.
---@param of integer?  How many items the delete of `entry` has left to bring back.
local function ask_replace(entry, older, cb, late, of)
  local target = entry.original_path
  local what = vim.fn.isdirectory(target) == 1 and "folder" or "file"
  local fate = "What is there now stays beside it under a new name: there is no trash for it."
  if permanent() then
    fate = 'What is there now is deleted for good (mode = "permanent").'
  elseif recycle.possible(target) then
    fate = "What is there now goes to the trash, or stays beside it when that does not work."
  end
  local question = ("A %s of this name is there again. Replace it with the one from the trash? "):format(
    what
  ) .. fate
  local together = (of or 1) > 1
  if together then
    question = question
      .. (' It is one of %d items deleted together: "No" leaves only this one in the trash.'):format(
        of
      )
  end
  local shown = one_line(path_util.relative(target))
  if M.confirm then return M.confirm(shown .. "\n" .. question, "replace it", cb) end
  if #vim.api.nvim_list_uis() == 0 then return cb(false) end
  if older then
    -- a delete of several items goes by its document
    if older.group then older = members_of(older.group)[1] or older end
    local skip = (
      together and ("Skip leaves all %d and undoes the delete before them: "):format(of)
      or "Skip undoes the delete before it: "
    ) .. one_line(path_util.relative(older.original_path))
    return confirm_choice(
      table.concat({ shown, question, skip }, "\n"),
      { "No", "Yes", "Skip" }, -- the first is focused
      function(choice)
        cb(choice == "Yes", choice == "Skip")
      end,
      { unprompted = late, default = 1 }
    )
  end
  ui_confirm({
    title = " Undo ",
    body = { shown },
    question = question,
    on_choice = cb,
    unprompted = late,
  })
end

local SHOWN = 5 -- names a summary lists of what came back

---@param entry TrashEntry
---@return string
local function restored_message(entry)
  local made = entry.made_folder
  return "Restored: "
    .. entry.original_path
    .. (made and (" (the folder " .. made .. " was gone and was made again)") or "")
end

---@param path string
---@return string
local function label(path)
  return one_line(path_util.relative(path))
end

---@param paths string[]
---@return string
local function labels(paths)
  return table.concat(vim.tbl_map(label, paths), ", ")
end

---@class Filetree.TrashUndo.GroupCtx
---@field older fun(places: string[]): TrashEntry?  What "Skip" would go on with when `places` are taken.
---@field skip fun(places: string[])            Leave the group for later.
---@field late boolean
---@field speak fun()  Say what is still to be said about the deletes passed on the way, before anything else.

---Bring back what is left of a group, the document first, and report it as one operation. Every taken place is asked
---about before anything is touched: "No" leaves that one item in the trash, "Skip" the whole group. A failure does
---not stop the others; it is reported with its path, and the entry stays in the history.
---@param group integer
---@param ctx Filetree.TrashUndo.GroupCtx
---@param done fun(ok: boolean, err: string?, first: TrashEntry, restored: TrashEntry[], stuck: boolean)
---  `stuck`: nothing came back, neither because of an answer of the person nor of trouble with a program.
local function restore_group(group, ctx, done)
  local members = members_of(group)
  local open = {} ---@type table<TrashEntry, string>  why it stays in the history
  local declined = false
  local replace = {} ---@type table<TrashEntry, true>
  local restored = {} ---@type TrashEntry[]
  -- from here on, not only once the questions are answered: the assets may still be going while one is open
  local was_taken_back = _taken_back[group]
  _taken_back[group] = true

  local function report()
    local back = vim.tbl_map(function(e)
      return e.original_path
    end, restored)
    local left = {}
    for _, e in ipairs(members) do
      if open[e] then
        left[#left + 1] = ("%s (%s)"):format(label(e.original_path), one_line(open[e]))
      end
    end
    local lost = _lost[group]
    local made, seen = {}, {} ---@type string[], table<string, true>
    for _, e in ipairs(restored) do
      if e.made_folder and not seen[e.made_folder] then
        seen[e.made_folder] = true
        made[#made + 1] = e.made_folder
      end
    end
    local msg
    if #left > 0 then
      msg = ("Restored %d of %d, open: %s. Still in the trash history"):format(
        #restored,
        #members,
        table.concat(left, ", ")
      )
    elseif #members == 1 then
      msg = "Restored: " .. back[1]
    else
      local names = labels(vim.list_slice(back, 1, SHOWN))
      if #back > SHOWN then names = ("%s and %d more"):format(names, #back - SHOWN) end
      msg = ("Restored %d items deleted together: %s"):format(#back, names)
    end
    if #made > 0 then msg = ("%s. Gone and made again: %s"):format(msg, labels(made)) end
    if lost then
      msg = ("%s. Deleted for good, cannot be brought back: %s"):format(msg, labels(lost))
    end
    if #members_of(group) == 0 then _lost[group] = nil end
    local first = members[1]
    for _, e in ipairs(members) do
      declined = declined or _troubled[e] == true
    end
    local stuck = #restored == 0 and #left > 0 and not declined
    -- a stuck one is told by the caller, with the others that could not come back
    if not stuck then
      ctx.speak()
      if #left > 0 or lost then
        notify.warn(msg)
      else
        notify.info(msg)
      end
    end
    done(#left == 0, #left > 0 and msg or nil, first, restored, stuck)
  end

  local i = 0
  ---A loop, not a call per item: a restore that fails at once answers at once, and a document with a
  ---thousand assets and an emptied trash would overflow the stack and leave the queue blocked.
  local function bring()
    while true do
      i = i + 1
      local entry = members[i]
      if not entry then return report() end
      if not open[entry] then
        local answered, waiting = false, false
        local function settled(ok, err)
          if answered then return end
          answered = true
          if ok then
            forget(entry)
            restored[#restored + 1] = entry
          else
            open[entry] = err or "unknown error"
          end
          if waiting then bring() end
        end
        local started, raised = pcall(M.restore, entry, settled, replace[entry], true)
        if not started then settled(false, tostring(raised)) end
        if not answered then
          waiting = true
          return
        end
      end
    end
  end

  local taken = vim.tbl_filter(function(e)
    -- one whose way back is refused is not asked about: nothing would be done with the answer
    return not way_back(e) and conflict.exists(e.original_path)
  end, members)
  local taken_places = vim.tbl_map(function(e)
    return e.original_path
  end, taken)

  local n = 0
  local function ask()
    n = n + 1
    local entry = taken[n]
    if not entry then return bring() end
    local answered = false
    local function answered_with(accepted, skip)
      if answered then return end
      answered = true
      if skip then
        _taken_back[group] = was_taken_back
        return ctx.skip(taken_places)
      end
      if accepted then
        replace[entry] = true
      else
        open[entry] = "the original place is taken"
        declined = true
      end
      ask()
    end
    ctx.speak()
    local older = ctx.older(taken_places)
    local started, raised =
      pcall(ask_replace, entry, older, answered_with, ctx.late or n > 1, #members)
    if not started then
      notify.error("Restore failed: " .. tostring(raised))
      answered_with(false)
    end
  end
  ask()
end

---Restore the last trashed item, in the background: returns at once, `cb(ok, err, entry)` follows
---once the system's program is done. When its old place is taken meanwhile the person is asked first
---(`ask_replace`); without a yes nothing is touched and the entry stays for the next `U`. "Skip" goes on
---with the entry before it; the skipped one keeps its place, so the next `U` comes to it first. Called again
---before that, the next one waits for it, so a row of `U` undoes the history newest first, exactly as
---one press after the other would.
---
---An entry that cannot be brought back does not hold up the ones before it: it is said, the entry stays in the
---history and its item in the trash, and the same `U` goes on with the delete before it, from another place: an
---older delete of the same path is not put where the newer one belongs. The next `U` tries it
---again first. Not after trouble with the program itself (`_troubled`): then `U` stops there.
---
---Items that were deleted together (`TrashEntry.group`) are one step: all that is left of them comes back
---(`restore_group`), and "Skip" passes over all of them.
---@param cb? Filetree.TrashUndo.Done
function M.restore_last(cb)
  -- by place, not by entry: an earlier delete from the same place finds it taken just the same
  local skipped = {} ---@type table<string, true>
  local skipped_groups = {} ---@type table<integer, true>
  local barred = {} ---@type table<string, true>  places this `U` could not bring back (`comparable`)
  local tried = {} ---@type table<TrashEntry, true>  the ones that failed: every other barred one was held back
  local spelled = {} ---@type table<string, string>
  ---@param place string
  ---@return string
  local function key(place)
    spelled[place] = spelled[place] or comparable(place)
    return spelled[place]
  end
  ---Also what lay inside a barred folder: bringing that back would make the folder anew, and the folder's own
  ---delete would then find its place taken.
  ---@param place string
  ---@return boolean
  local function is_barred(place)
    local at = key(place) ---@type string?
    while at do
      if barred[at] then return true end
      at = at:match("^(.+)/[^/]*$")
    end
    return false
  end
  ---The newest entry that was not skipped. `but_places` and `but_group` count as skipped for this look.
  ---@param but_places string[]?
  ---@param but_group integer?
  ---@return TrashEntry?
  local function newest(but_places, but_group)
    -- a group is passed over as a whole: when skipped, or when every place it came from is
    local alive = {} ---@type table<integer, true>
    local function free(place)
      return not skipped[place] and not vim.tbl_contains(but_places or {}, place)
    end
    local held = {} ---@type table<integer, true>  a group with a place that is barred
    for _, e in ipairs(_history) do
      if e.group and free(e.original_path) then alive[e.group] = true end
      if e.group and is_barred(e.original_path) then held[e.group] = true end
    end
    for _, e in ipairs(_history) do
      if e.group then
        if
          alive[e.group]
          and not held[e.group]
          and not skipped_groups[e.group]
          and e.group ~= but_group
        then
          return e
        end
      elseif not is_barred(e.original_path) and free(e.original_path) then
        return e
      end
    end
    return nil
  end
  ---The deletes this `U` passed because they cannot be brought back: said in one go, when there is something else
  ---to say or at the end, not one by one (an emptied trash would fill the screen).
  ---@type { what: string, why: string, alone: fun() }[]
  local passed = {}
  ---@param more boolean  Whether an older delete is gone on with.
  local function speak(more)
    local n = #passed
    if n == 0 then return end
    local going = more and ". Going on with the delete before " .. (n == 1 and "it" or "them") or ""
    if n == 1 and not more then
      passed[1].alone()
    elseif n == 1 then
      notify.warn(
        ("%s stays in the history and in the trash (%s)%s"):format(
          passed[1].what,
          one_line(passed[1].why),
          going
        )
      )
    else
      local names = {}
      for i = 1, math.min(n, SHOWN) do
        names[i] = passed[i].what
      end
      local list = table.concat(names, ", ")
      if n > SHOWN then list = ("%s and %d more"):format(list, n - SHOWN) end
      notify.warn(
        ("%d deletes could not be brought back and stay in the history and in the trash: %s. The first: %s%s"):format(
          n,
          list,
          one_line(passed[1].why),
          going
        )
      )
    end
    passed = {}
  end
  local job
  local late = M.busy()
  ---@param release fun()
  function job(release)
    -- the newest entry when it is this one's turn: the one before may have taken its own off
    local entry = newest()
    if not entry then
      -- `U` with nothing to undo said nothing at all, so a press looked like it was lost
      notify.info("Nothing to undo: the trash history is empty")
      answer(cb, false, "Trash history is empty", nil)
      return release()
    end
    local function finished(ok, err)
      if ok then forget(entry) end
      answer(cb, ok, err, entry)
      release()
    end
    ---Note one that cannot come back. Whether there is a delete before it; if so, this `U` goes on with it.
    ---@param what string
    ---@param why string
    ---@param alone fun()  What is said when it is the only one and nothing follows.
    ---@return boolean
    local function go_on(what, why, alone)
      passed[#passed + 1] = { what = what, why = why, alone = alone }
      if not newest() then
        speak(false)
        -- an older one of a barred place was left where it is: not silently
        local held = false
        for _, e in ipairs(_history) do
          held = held or (not tried[e] and is_barred(e.original_path))
        end
        if held then
          notify.warn(
            "An earlier delete from the same place, or from inside it, is not brought back now; it stays in the trash"
          )
        end
        return false
      end
      -- what is asked from here on comes unexpected: a key on its way to the buffer must not answer it
      late = true
      -- not from in here: many in a row that fail at once would overflow the stack
      vim.schedule(function()
        job(release)
      end)
      return true
    end
    ---Run `fn`; when it raises before its program ran nothing will answer: say so, and free the queue.
    local function guarded(fn, ...)
      local started, raised = pcall(fn, ...)
      if started then return end
      local why = tostring(raised)
      speak(false)
      notify.error("Restore failed: " .. why)
      answer(cb, false, why, entry)
      release()
    end
    local group = entry.group
    if group then
      return guarded(restore_group, group, {
        late = late,
        speak = function()
          speak(true)
        end,
        older = function(places)
          return newest(places, group)
        end,
        skip = function(places)
          skipped_groups[group] = true
          for _, place in ipairs(places) do
            skipped[place] = true
          end
          notify.info("Skipped, still in the history: " .. labels(places))
          job(release)
        end,
      }, function(ok, err, first, restored, stuck)
        if stuck then
          skipped_groups[group] = true
          for _, member in ipairs(members_of(group)) do
            barred[key(member.original_path)] = true
            tried[member] = true
          end
          local function alone()
            notify.warn(err)
          end
          local what = label(first.original_path) .. " and what was deleted with it"
          if go_on(what, err, alone) then return end
        end
        answer(cb, ok, err, first, restored)
        release()
      end)
    end
    ---Bring `entry` back.
    ---@param replace boolean?
    local function attempt(replace)
      local answered = false
      local function outcome(ok, err)
        if answered then return end
        answered = true
        local function failure()
          notify.error("Restore failed: " .. (err or "unknown error"))
        end
        if ok then
          speak(true)
          notify.info(restored_message(entry))
        elseif _troubled[entry] then
          speak(false)
          failure()
        else
          barred[key(entry.original_path)] = true
          tried[entry] = true
          if go_on(entry.original_path, err or "unknown error", failure) then return end
        end
        finished(ok, err)
      end
      local started, raised = pcall(M.restore, entry, outcome, replace, true)
      if not started and not answered then
        _troubled[entry] = true
        outcome(false, tostring(raised))
      end
    end
    if way_back(entry) or not conflict.exists(entry.original_path) then return attempt() end
    speak(true)
    guarded(ask_replace, entry, newest({ entry.original_path }), function(accepted, skip)
      if skip then
        skipped[entry.original_path] = true
        notify.info("Skipped, still in the history: " .. entry.original_path)
        return job(release)
      end
      if accepted then return attempt(true) end
      notify.warn(
        ("Not restored: %s is taken. The deleted one is still in the trash; undo again once the place is free"):format(
          entry.original_path
        )
      )
      finished(false, "the original place is taken")
    end, late)
  end
  _queue[#_queue + 1] = job
  pump()
end

---Whether a restore is running or waiting (specs).
---@return boolean
function M.busy()
  return _busy or #_queue > 0
end

---How long one restore program may run (ms). A PowerShell that hangs (a stuck COM call) would
---otherwise hold every later `U` in the queue for good; when it is over, the restore fails with a
---message saying so (code 124).
M.TIMEOUT_MS = 120000

---@internal
---Start a program without waiting for it: `cb(ok, output, code)` on the main loop, exactly once,
---also when it cannot be started at all (code -1) or ran past `M.TIMEOUT_MS` (code 124). Specs
---replace it.
---@param argv string[]
---@param cb fun(ok: boolean, output: string, code: integer)
function M._run(argv, cb)
  require("lib.nvim.cross.run_argv").run_async_captured(argv, function(ok, out, code, stderr, sig)
    if code == 124 then
      return cb(false, ("%s did not finish within %d s"):format(argv[1], M.TIMEOUT_MS / 1000), 124)
    end
    -- ended by a signal, it may have stopped halfway and says nothing itself. Its `code` is 0, or 128 + signal
    -- with a newer lib.nvim: the signal alone decides.
    if (sig or 0) ~= 0 then
      return cb(false, ("%s was stopped by signal %d"):format(argv[1], sig), 128 + sig)
    end
    -- on failure the reason is on stderr (PowerShell, mv) or, when it did not start, in `out`
    local text = ok and out or ((stderr and stderr ~= "") and stderr or out)
    cb(ok, text or "", code)
  end, nil, { timeout_ms = M.TIMEOUT_MS })
end

---@internal
---Put back the `REF!` markers this delete's cleanup wrote — the mirror of the
---rewrite `trash` ran once the file was gone. Undoing the delete without this
---leaves every referencing file pointing at `REF!` for a file that is back.
---
---Strictly after the file itself is restored, mirroring the delete's own
---order (trash first, refs after), and only for a token that is still on the
---refs undo stack: an already-reverted or trimmed-off token is reported, not
---silently treated as done, since those references stay broken and the user
---has to fix them by hand.
---
---A missing `refs_undo_id` usually just means the delete had no incoming refs
---at all, nothing to say. But it can also mean the rewrite that WOULD have
---attached one is still in flight -- `M.attach_refs` runs strictly after the
---delete's (possibly multi-tick, for a wide fan-in) reference rewrite
---finishes, and `U` has no reason to wait for that. `_pending` (set right
---before that rewrite started) is what tells the two apart, so this warns
---instead of leaving the user to discover -- with no message at all -- that
---some of the file's links still read `REF!` after "restoring" it.
---@param entry TrashEntry
local function restore_refs(entry)
  local id = entry.refs_undo_id
  if not id then
    if _pending[entry.original_path] then
      notify.warn(
        "Reference cleanup for this delete is still running -- its links may still "
          .. "read REF! once it finishes; you will be asked then whether to revert them"
      )
    end
    return
  end

  M.revert_refs(id, entry.refs_count)
end

---Revert the reference rewrite of a delete (the refs undo token `id`), and say what came of it.
---@param id integer
---@param refs_count integer?
function M.revert_refs(id, refs_count)
  local ok_refs, apply = pcall(require, "filetree.refs.apply")
  if not ok_refs then return end

  if not apply.has_token(id) then
    notify.warn(
      string.format(
        "%d reference(s) marked REF! for this delete could not be restored "
          .. "(already reverted, or dropped from the refs undo history)",
        refs_count or 0
      )
    )
    return
  end

  apply.undo_by_id(id, function(restored, files, _, skipped)
    if restored > 0 then
      local msg = string.format("Restored %d reference line(s) in %d file(s)", restored, files)
      -- Partial restores are the normal outcome once a line was rewritten
      -- again by a LATER operation (one line can hold links to several files):
      -- putting the old target back would undo that newer change too, so the
      -- line is left as it is -- and said so, because it still reads REF!.
      if skipped > 0 then
        notify.warn(msg .. string.format("; %d line(s) changed since, left as-is", skipped))
      else
        notify.info(msg)
      end
    else
      notify.warn("References were not restored (files changed since the delete?)")
    end
  end)
end

---Start the program that brings the entry's item back, on the platform it was deleted on.
---@param entry TrashEntry
---@param written fun(ok: boolean, err: string?)
local function bring_back(entry, written)
  local problem, missing = way_back(entry)
  if problem then return written(false, "Could not restore — " .. problem) end
  local plat = entry.platform
  local wsl_linux_side = plat == "wsl"
    and not require("filetree.features.fileops.trash.platform").wsl_windows_side(
      entry.original_path
    )
  -- the Recycle Bin restore makes a missing folder itself, on a drive that may not be seen from here
  local by_windows = plat == "windows" or (plat == "wsl" and not wsl_linux_side)
  local no_folder, take_away = make_folders(by_windows and {} or missing)
  if no_folder then return written(false, "Could not restore — " .. no_folder) end
  local function done(ok, err, troubled)
    if troubled then _troubled[entry] = true end
    if not ok then
      take_away()
    elseif #missing > 0 then
      entry.made_folder = missing[#missing]
    end
    written(ok, err)
  end
  if plat == "windows" then
    local since, till = window(entry)
    restore_windows(entry, entry.original_path, spellings(entry.original_path), since, till, done)
  elseif plat == "wsl" and not wsl_linux_side then
    -- The recycle bin records the Windows path: /mnt/c/x -> C:/x (no wslpath: the file is gone, and
    -- `wslpath -w` wants it to exist).
    local paths = {}
    for _, path in ipairs(spellings(entry.original_path)) do
      local win, n = path:gsub("^/mnt/(%a)", function(d)
        return d:upper() .. ":"
      end)
      if n == 1 then paths[#paths + 1] = win end
    end
    -- No window of time: the clock of WSL can lag behind Windows' after a sleep. What was noted of the item tells
    -- it then, and without that any older delete of the path would do.
    if not entry.mtime then
      return done(
        false,
        "Could not restore — nothing was noted that tells this delete from an older one of the same path; "
          .. "nothing was moved, restore it from the Recycle Bin"
      )
    end
    restore_windows(entry, paths[1], paths, nil, nil, done)
  else
    restore_linux_mac(entry, done)
  end
end

---@param from string
---@param to string
---@return boolean ok
---@return string? err
local function rename(from, to)
  local resumes = {}
  local ok, err = fsops.rename_file(from, to, {
    on_retry = function()
      local _, resume = watchers.path(from)
      resumes[#resumes + 1] = resume
    end,
  })
  for _, resume in ipairs(resumes) do
    resume()
  end
  return ok and true or false, err
end

---A free name beside `path` for what is replaced there: `note (replaced 2026-01-31 12.00.00).md`.
---@param path string
---@return string
local function name_beside(path)
  local dir = path_util.parent(path)
  local base, ext = path_util.basename(path), ""
  if vim.fn.isdirectory(path) == 0 then
    local stem, tail = base:match("^(.+)(%.[^.]+)$")
    if stem then
      base, ext = stem, tail
    end
  end
  local stamp = (" (replaced %s)"):format(os.date("%Y-%m-%d %H.%M.%S"))
  -- a file name has at most 255 bytes, and `unique_name` may add a number: cut on a character
  local room = 245 - #stamp - #ext
  if #base > room and room > 0 then base = base:sub(1, room + vim.str_utf_start(base, room + 1)) end
  local name = base .. stamp .. ext
  if conflict.exists(dir .. "/" .. name) then
    name = conflict.unique_name(dir, name, {}, ext == "")
  end
  return dir .. "/" .. name
end

---Bring the entry's item back to a place that is taken. What lies there is renamed aside (`name_beside`), the item
---is restored, and only then the other one goes to the trash (`recycle.put`) -- or stays beside it, when there is no
---trash that is sure to keep it. When the restore fails it goes back to its place. At no point is anything deleted.
---
---In the trash it gets an undo entry like any delete. It went there under its name beside, so the next `U` puts it
---next to the restored item, without a question. Under the old one that `U` would find the place taken, ask again,
---swap the two, and so on.
---@param entry TrashEntry
---@param done fun(ok: boolean, err: string?)
local function swap(entry, done)
  local target = entry.original_path
  local aside = name_beside(target)
  local _, resume = watchers.path(target)
  local moved, move_err = rename(target, aside)
  if not moved then
    resume()
    return done(false, "could not clear the place: " .. tostring(move_err))
  end

  local before = M.before(aside)
  local function recycled(result)
    if result.ok then
      local replaced = new_entry(aside, before)
      replaced.platform = entry.platform
      -- the entry leaves first, so that `max_history` does not drop one too many
      forget(entry)
      table.insert(_history, 1, replaced)
      notify.info("What lay there is in the trash; undo again brings it back as " .. aside)
    else
      notify.warn(
        ("What lay there is not in the trash (%s). It is now %s"):format(
          tostring(result.err),
          result.path or aside
        )
      )
    end
    done(true)
  end

  local answered = false
  local function restored(ok, err)
    if answered then return end
    answered = true
    resume()
    local there = conflict.exists(target)
    if ok and there then return recycle.put(aside, recycled) end
    local why = tostring(err or ("nothing arrived at " .. target))
    local back, back_err = false, "something else lies there now"
    if not there then
      back, back_err = rename(aside, target)
    end
    if not back then
      why = ("%s; what lay there is now %s (%s)"):format(why, aside, tostring(back_err))
    end
    done(false, why)
  end
  -- a raise before the program ran is a failure like any other: nobody above knows of the one set aside
  local started, raised = pcall(bring_back, entry, restored)
  if not started then restored(false, tostring(raised)) end
end

---Restore a specific history entry, together with the references that
---delete marked `REF!` (see `M.attach_refs`). In the background: returns at
---once, `cb(ok, err, entry)` follows when the system's program is done. Does not
---touch the history (`M.restore_last` does) and does not queue: use
---`M.restore_last` for `U`.
---Something that lies at the old place is not touched and the restore fails, unless `replace` is set.
---@param entry TrashEntry
---@param cb? Filetree.TrashUndo.Done
---@param replace? boolean  The person agreed to replace what lies there now: it goes to the trash or stays
---  beside the item (`swap`). With `mode = "permanent"` it is deleted once the item is back.
---@param quiet? boolean  Say nothing about the outcome: the caller reports it with others.
function M.restore(entry, cb, replace, quiet)
  _troubled[entry] = nil
  entry.made_folder = nil
  local function done(ok, err)
    if ok then
      if not quiet then notify.info(restored_message(entry)) end
      -- Only once the file is actually back: reference cleanup follows the file,
      -- never the other way round (a failed restore must not un-break links to
      -- something that is still deleted).
      local fine, raised = pcall(restore_refs, entry)
      if not fine then notify.error("Restoring the references failed: " .. tostring(raised)) end
    elseif not quiet then
      notify.error("Restore failed: " .. (err or "unknown error"))
    end
    answer(cb, ok, err, entry)
  end
  local problem = way_back(entry)
  if problem then return done(false, "Could not restore — " .. problem) end
  if replace and conflict.exists(entry.original_path) and not permanent() then
    return swap(entry, done)
  end
  if replace then
    -- what lies there is deleted once the item is back: nothing is started where that would reach into a mount
    local mounted = conflict.exists(entry.original_path)
      and require("filetree.features.fileops.trash.xdg").mounted(entry.original_path)
    if mounted then return done(false, "what lies there is not deleted for good, " .. mounted) end
    return conflict.replace_async(entry.original_path, function(written)
      bring_back(entry, written)
    end, done)
  end
  bring_back(entry, done)
end

---`M.restore`, waited for: for scripts and live checks (`TESTS/live/`) that need the outcome in
---line. Never from a key: the editor stands still while it waits.
---@param entry TrashEntry
---@param timeout_ms? integer  Default 30 s; nil, "timed out" when it is over.
---@return boolean|nil ok
---@return string? err
function M.restore_blocking(entry, timeout_ms)
  local done, got_ok, got_err = false, nil, nil
  M.restore(entry, function(ok, err)
    done, got_ok, got_err = true, ok, err
  end)
  if not vim.wait(timeout_ms or 30000, function()
    return done
  end, 20) then
    return nil, "timed out"
  end
  return got_ok, got_err
end

---Display history in a floating scratch buffer.
function M.show_history()
  if #_history == 0 then
    notify.info("Trash history is empty")
    return
  end

  local lines = { "Trash History (newest first)", string.rep("─", 50) }
  for i, e in ipairs(_history) do
    local name = one_line(e.name) .. (e.role == "asset" and " [asset]" or "")
    lines[#lines + 1] = string.format("[%02d] %s  (%s)", i, name, e.trashed_at)
    lines[#lines + 1] = "      " .. one_line(e.original_path)
    local together = e.group and #members_of(e.group) or 0
    if together > 1 then
      lines[#lines + 1] = string.format("      one delete of %d items: undone together", together)
    end
    if (e.refs_count or 0) > 0 then
      lines[#lines + 1] = string.format("      + %d reference(s) marked REF!", e.refs_count)
    end
  end

  local width = math.min(80, vim.o.columns - 4)
  local height = math.min(#lines, vim.o.lines - 6)

  kit.viewer({
    lines = lines,
    title = "Trash History",
    filetype = "filetree-trash",
    width = width,
    height = height,
  })
end

return M
