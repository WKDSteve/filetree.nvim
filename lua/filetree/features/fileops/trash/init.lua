---@module 'filetree.features.fileops.trash'
---@brief Send files to system trash with in-session undo support.
---@description
--- Moves the node's file/directory to the system trash (platform-specific) and
--- records it for later restoration. Integrates with the safety feature for
--- optional pre-trash backup.
---
--- `mode = "permanent"` (opt-in; default is "trash") skips the OS trash
--- entirely and deletes the path for good via the same libuv/Vim-builtin
--- primitive `util.conflict` already uses for an "Overwrite" paste — no
--- shell, no undo, no trash history entry: there is nothing left to
--- restore, so `U`/`:Filetree trash history` have nothing to show for it.
---
--- Deleting `d` (current node, or all marked nodes if any are marked):
---   - `confirm = false`: deletes everything straight away, no prompt. No references or assets are looked up.
---   - a single item: one y/N.
---   - multiple items: ONE batch chooser (via the shared hover_select float)
---     offering "delete all at once" / "confirm each individually" / "cancel",
---     instead of prompting once per file. "delete all at once" looks up no references or assets either.
--- On a Windows drive nothing is deleted for good without a question of its own, whatever `confirm` says: the trash
--- program does that where there is no Recycle Bin, and calls it a success (see trash.guard and `send` below).
---
--- Every successful delete force-closes any buffer still open for the deleted
--- file (or, for a directory, nested under it) so a stale buffer never lingers
--- pointing at a file that no longer exists (see util.buffer.close_for_path).
---
--- The single-item confirm popup also runs both directions of the reference
--- engine: incoming refs (other files pointing at the one being deleted —
--- offered to mark REF!) and outgoing asset links (files the one being
--- deleted points at, under a configured assets folder — offered for
--- cascade-deletion when nothing else still references them). Neither exists for a
--- multi-item "delete all at once" batch, same as before this feature.
--- "Inspect first" goes through the refs (the picker, where there are any) and then the assets
--- (`trash.asset_picker`, a checklist, unless `refs.outgoing_assets.on_delete = "auto"`).
--- With `mode = "permanent"` a delete that takes assets along is typed (`delete`), from every dialog and in "auto"
--- mode too: it is more than the one file that was asked about.
--- An asset that is not a proven orphan (the search was cut short, a file or folder could not be read, a link leads
--- outside the assets folder) is kept and named with the reason, in "auto" mode too; one that changed after it was
--- checked is left where it is.
---
--- A document and the assets that go with it are one delete for `U`: their history entries share a group, and one
--- press brings all of them back (`undo.restore_last`). What was deleted for good has no entry and is named.
---
--- That makes a delete two mutations, so `U` undoes two: the incoming-ref
--- rewrite's undo token is handed to the trash history entry this delete
--- created (`undo.attach_refs`), and restoring the file reverts exactly that
--- rewrite — not merely "the last reference update", which a rename in the
--- meantime would have made someone else's.
---
--- Keymaps (in tree buffer, default):
---   d            Trash current node (or all marked nodes)
---   U            Undo last trash operation (file + its REF! markers)
---   <leader>th   Show trash history

local trash_platform = require("filetree.features.fileops.trash.platform")
local guard = require("filetree.features.fileops.trash.guard")
local undo = require("filetree.features.fileops.trash.undo")
local notify = require("filetree.util.notify").create("[filetree.trash]")

local buffer = require("filetree.util.buffer")
-- The same cross-platform (no shell) recursive delete `copy_move`'s
-- "Overwrite" resolution already uses — reused here for `mode = "permanent"`
-- instead of a second delete primitive.
local conflict = require("filetree.util.conflict")
local symlink_util = require("filetree.util.symlink")
local confirm_choice = require("filetree.util.confirm_choice")
local confirm_typed = require("filetree.util.confirm_typed")
local ui_confirm = require("filetree.util.confirm")
local refs_picker = require("filetree.util.refs_picker")
local asset_picker = require("filetree.features.fileops.trash.asset_picker")
-- References that would dangle once the file is gone (markdown links only —
-- see refs.for_delete), AND assets the file itself links out to that would be
-- orphaned by its deletion (refs.outgoing_assets). This feature decides what to
-- do with both before the delete happens.
local refs = require("filetree.refs")
local settled = require("filetree.refs.settled")
-- Optional: progress indicator for a multi-item batch (no other feedback
-- otherwise while several files are sent to trash one after another).
-- No-op (returns nil) when lib.nvim isn't installed.
local progress = require("filetree.util.progress")
-- Release the directory-watcher handles (neo-tree's and the own tree's) before
-- the external trash command touches the path.
local release = require("filetree.util.release")
local bind = require("filetree.util.bind")
local hooks = require("filetree.util.hooks")

local M = {}

---@type FiletreeTrashConfig
local DEFAULTS = {
  enabled = false,
  -- "permanent" is opt-in: it is a genuine, unrecoverable delete (no OS
  -- trash, no `U`/history entry), so the safer default stays "trash" even
  -- though it costs an extra config line to opt into "gone for good".
  mode = "trash",
  -- Deliberately true, unlike copy_move/rename_batch's confirm=false default:
  -- trashing is the one destructive action here whose target files aren't
  -- necessarily what the user thinks they are (mis-clicks on the wrong node,
  -- accidental multi-mark deletes) and it's meaningfully harder to notice/
  -- undo than a move or rename. Override with `confirmations = false` (or
  -- `features.trash.confirm = false`) to opt back out.
  confirm = true,
  use_safety = false,
  dry_run = false,
  -- How many trashed items stay undoable. 0 = unlimited. A document and its assets are never cut apart.
  max_history = 50,
  keymap = "d",
  keymap_undo = "U",
  keymap_history = "<leader>th",
}

---@type FiletreeTrashConfig
local _cfg = vim.deepcopy(DEFAULTS)

---Option schema (see `filetree.config.schema`): exactly what
---`features.trash` accepts. Keep it in step with the keys this module reads;
---`TESTS/config_schema.lua` fails when it drifts.
---@type FiletreeSchema
M.SCHEMA = {
  mode = { "string", enum = { "trash", "permanent" } },
  confirm = "boolean",
  use_safety = "boolean",
  dry_run = "boolean",
  max_history = { "number", min = 0 },
  keymap = "keymap",
  keymap_undo = "keymap",
  keymap_history = "keymap",
  -- Deprecated, migrated by config/init.lua's apply_legacy_refs().
  check_markdown_refs = "boolean",
  refs_picker_prefer = { "string", enum = { "auto", "telescope", "fzf-lua", "quickfix" } },
}

---@type FiletreeAdapter?
local _adapter = nil

-- ── Helpers ───────────────────────────────────────────────────────────────────

---@internal
---Whether `path` is going to be gone for good.
---@return boolean
local function is_permanent()
  return _cfg.mode == "permanent"
end

---@internal
---A caller that already validated `path` at gather time (e.g.
---`link_create.M.delete()` checking it IS a symlink, never a real file) can
---ask for that same guarantee to be re-checked right before each path is
---actually acted on, by passing `require_symlink = true` through
---`M.delete`/`M.delete_current`'s `opts`. This is a plain call-scoped
---argument, not a persistent registry keyed by path — nothing to leak or
---go stale if a delete is later cancelled, declined, or never reaches an
---OS-level delete call at all, and every code path that can actually touch
---disk (the per-path `do_trash` chain AND the batched `run_all_batched`,
---which bypasses `do_trash` entirely) checks it, not just one of them.
---
---Not a mathematical guarantee: the trash-mode delete itself still runs via
---a separately spawned OS process (`trash_platform.send`/`send_batch`),
---whose own startup latency (measured at "several hundred milliseconds" for
---the Windows PowerShell backend — see `trash/platform.lua`) sits between
---this check and the moment that process actually touches the path. This
---closes the large, unbounded window (an async ref/asset scan plus an
---interactive confirm dialog the user can leave open indefinitely) down to
---that external process's own, much smaller and bounded startup cost — not
---to zero.
---@param path string
---@param require_symlink boolean|nil
---@return boolean ok  false already notified why; caller just bails.
local function symlink_still_ok(path, require_symlink)
  if not require_symlink then return true end
  if symlink_util.is_link(path) then return true end
  notify.warn(
    "Skipped — no longer a symlink (something else changed it in the meantime): " .. path
  )
  return false
end

---@internal
---The confirm question for `path` (or the whole-batch variant when `path`
---is omitted) — worded so a permanent delete never reads like a trash
---(recoverable) one, since the two share every dialog in this module.
---
---Also branches on whether the SINGLE path being trashed is itself a
---symlink: "Send to trash?" reads exactly like "delete this file" with
---nothing to tell the two apart, which is precisely what prompted this —
---trashing a symlink only ever removes the link dirent (the OS-level
---primitive never follows it), the target is never touched, and that needs
---to be said in the question itself rather than left to be inferred from the
---"Type: link (symlink)" line in the popup body above it.
---@param path string?  Only used to detect a symlink (never appended for
---                     display — the popup body already shows it via node_info).
---@param extra string?  Appended as-is (e.g. " (2 ref(s) will be marked REF!)").
---@return string
local function confirm_question(path, extra)
  local symlink = path ~= nil and symlink_util.is_link(path)
  local q
  if symlink then
    q = is_permanent() and "Permanently delete symlink (target is not touched, cannot be undone)?"
      or "Send symlink to trash (target is not touched)?"
  else
    q = is_permanent() and "Permanently delete (cannot be undone)?" or "Send to trash?"
  end
  if extra then q = q .. extra end
  return q
end

---@internal
---"Moved N/M to trash" vs "Permanently deleted N/M" — see `confirm_question`.
---
---A dry-run reports in the conditional too. Every individual step of it
---already says "[dry-run] would …", so a closing "Moved 1/1 to trash" was the
---one line of the whole run claiming something had actually happened.
---@param ok_count integer
---@param total integer
---@param gone integer?  How many of `ok_count` were deleted for good, for want of a trash.
---@return string
local function summary_line(ok_count, total, gone)
  if _cfg.dry_run then
    if is_permanent() then
      return string.format("[dry-run] would permanently delete %d/%d", ok_count, total)
    end
    return string.format("[dry-run] would move %d/%d to trash", ok_count, total)
  end
  if is_permanent() then return string.format("Permanently deleted %d/%d", ok_count, total) end
  gone = gone or 0
  local line = string.format("Moved %d/%d to trash", ok_count - gone, total)
  return gone > 0 and ("%s, %d deleted without it"):format(line, gone) or line
end

---@internal
---What the question says about open buffers with unsaved changes: they are closed with the file, and `U` brings back
---the file as it was saved last. nil when there is none.
---@param paths string[]
---@return string?
local function unsaved_note(paths)
  local count = #buffer.unsaved_for_paths(paths)
  if count == 0 then return nil end
  return count == 1 and "unsaved changes in an open buffer are lost"
    or ("unsaved changes in %d open buffers are lost"):format(count)
end

---Single-item y/N confirm for the SYNCHRONOUS `M.delete(path)` API path only
---(direct/programmatic callers, not the interactive `d` keymap — that goes
---through the nicer async `confirm_popup` below). Deliberately stays on the
---blocking native `vim.fn.confirm` rather than `kit.confirm`: `M.delete`
---returns a boolean synchronously, and kit.confirm is callback-based, so
---switching here would turn `M.delete` async and break its documented
---return contract for any external caller. Same category as the
---`replacer.nvim`/`diff.nvim` kit-migration exceptions — not a quick win.
---@param path string
---@return boolean confirmed
local function confirm(path)
  local unsaved = unsaved_note({ path })
  local question = confirm_question(path, unsaved and (" (%s)"):format(unsaved))
  local answer = vim.fn.confirm(question, "&Yes\n&No", 2) -- native-prompt: M.delete answers synchronously (documented)
  return answer == 1
end

-- A question that opens later than this after the key press comes unasked: other keys are being pressed by then.
local LATE_MS = 250

-- How many names a question lists.
local MAX_NAMES = 5

---@internal
---Whether the items that have no trash (`no_trash` in their result) are to be deleted all the same. Nobody there to
---answer: no.
---@param paths string[]
---@param results TrashResult[]  of `paths`, same order
---@param cb fun(yes: boolean)
local function ask_no_trash(paths, results, cb)
  if #vim.api.nvim_list_uis() == 0 then return cb(false) end
  local lines, count = {}, { ["put back"] = 0, unsure = 0 }
  for i, path in ipairs(paths) do
    local why = results[i].no_trash --[[@as "put back"|"unsure"]]
    count[why] = count[why] + 1
    if i <= MAX_NAMES then
      lines[i] = (require("filetree.util.path").relative(path):gsub("%c", "?"))
    end
  end
  if #paths > MAX_NAMES then lines[#lines + 1] = ("… and %d more"):format(#paths - MAX_NAMES) end
  if count["put back"] > 0 then
    lines[#lines + 1] = ("%d item(s): there is no trash there. Still in place."):format(
      count["put back"]
    )
  end
  if count.unsure > 0 then
    lines[#lines + 1] = ("%d item(s): not certain that there is a trash there. Still in place."):format(
      count.unsure
    )
  end
  lines[#lines + 1] = "Delete for good? U cannot bring it back."
  -- it comes when the trash program is done: whoever presses `d` for the next file must not answer it
  confirm_typed(table.concat(lines, "\n"), "delete", cb)
end

local identity = conflict.identity

---@internal
---For `mode = "permanent"`: note what lies at `path` when its delete is asked about, and give `do_trash` the
---check for right before it goes. nil in trash mode, where the item can be brought back.
---@param path string
---@return (fun(): boolean)?
local function asked_about_check(path)
  if not is_permanent() then return nil end
  local id = identity(path)
  return function()
    if conflict.unchanged(path, id) then return true end
    notify.warn("Not deleted, it is not what the question was about any more: " .. path)
    return false
  end
end

---@internal
---Send `paths` to the trash, with the directory watchers on them released meanwhile. What has no trash is asked
---about; with a yes it is deleted, and its result has `gone` set: there is nothing `U` could bring back.
---
---The trash command runs in a SEPARATE process (mv / trash / gio), so unlike
---cross.fs.mutate it has no on_retry retry seam. Instead, proactively release
---any watcher holding a path (or a subpath) open before spawning it —
---otherwise our own libuv handle causes the very Windows sharing violation the
---external move would then fail on. libuv closes handles asynchronously, so
---give the close a moment to land before the external process runs. This used
---to be a blocking `vim.wait(20)`; vim.defer_fn yields to the loop for the
---same 20ms without freezing the editor, which is what actually lets the
---close callbacks run. For a whole batch that is paid once.
---@param paths string[]
---@param cb fun(results: Filetree.Trash.Sent[])  One per path, same order.
---@param require_symlink boolean|nil  see `symlink_still_ok`'s doc comment
---@param still_ok (fun(asking: boolean?): boolean)?  Asked right before anything is done to the (single) path;
---  false means leave it, and whoever answers says why. `asking`: it is only about to be asked about.
local function send(paths, cb, require_symlink, still_ok)
  ---@param how fun(paths: string[], cb: fun(results: TrashResult[]))
  ---@param which string[]
  ---@param done fun(results: TrashResult[])
  local function released(how, which, done)
    local count, resume = release.paths(which)
    local function spawn()
      if still_ok and not still_ok() then
        resume()
        return done({ { ok = false, skipped = true } })
      end
      how(which, function(results)
        resume() -- the own tree watches again whatever is still there
        done(results)
      end)
    end
    if count > 0 then
      vim.defer_fn(spawn, 20)
    else
      spawn()
    end
  end

  released(guard.send, paths, function(results)
    local index, left, why, asked_about = {}, {}, {}, {}
    for i, path in ipairs(paths) do
      if results[i] and results[i].no_trash then
        index[#index + 1], left[#left + 1], why[#why + 1] = i, path, results[i]
      end
    end
    if #left == 0 then return cb(results) end
    -- what `U` has taken back meanwhile is not asked about either
    if still_ok and not still_ok(true) then return cb({ { ok = false, skipped = true } }) end
    for n, path in ipairs(left) do
      asked_about[n] = identity(path)
    end
    ask_no_trash(left, why, function(yes)
      if not yes then return cb(results) end
      released(
        function(which, done)
          local n, unlinked = 0, {}

          ---Whether `path` is still what the question was about. Another link of one of the files deleted here
          ---reads with a new change time, and that was this delete.
          local function still(path, asked)
            local now = identity(path)
            if not now or not asked then return false end
            for _, gone in ipairs(unlinked) do
              if vim.deep_equal(gone, asked) then now.ctime = asked.ctime end
            end
            return vim.deep_equal(now, asked)
          end

          local function step()
            n = n + 1
            local path = which[n]
            if not path then return done(why) end
            local function answer(result)
              why[n] = { ok = result.ok, err = result.err, gone = result.ok }
              step()
            end
            -- the question can stay open for as long as it likes
            if not symlink_still_ok(path, require_symlink) then
              answer({ ok = false, err = "no longer a symlink" })
            elseif not still(path, asked_about[n]) then
              answer({ ok = false, err = "it is not what the question was about any more" })
            elseif why[n].no_trash == "unsure" then
              trash_platform.send(path, answer) -- maybe there is a bin after all
            else
              -- a file (see trash.guard): not the call that would take a folder with all that is in it
              local ok, err = vim.uv.fs_unlink(path)
              if ok then unlinked[#unlinked + 1] = asked_about[n] end
              answer({ ok = ok == true, err = not ok and tostring(err) or nil })
            end
          end
          step()
        end,
        left,
        function(final)
          for n, i in ipairs(index) do
            results[i] = final[n]
          end
          cb(results)
        end
      )
    end)
  end)
end

---@class Filetree.Trash.Sent : TrashResult
---@field gone boolean?     Deleted without a trash, as the user agreed to.
---@field skipped boolean?  Left alone because `still_ok` said so.

---Actually delete one path — NO confirmation (the caller has already handled
---that, at whatever granularity). Force-closes any open buffer for the file
---(or, for a directory, nested under it) so a stale buffer never lingers
---pointing at a deleted file. Does NOT refresh the tree; callers refresh once
---after a whole batch.
---
---`mode = "trash"` (default) sends to the OS trash and records undo;
---`mode = "permanent"` deletes for good via `util.conflict` — no undo, no
---history entry, since there is nothing left to restore.
---@param path string
---@param cb fun(ok: boolean, gone: boolean?)  invoked on the main loop once the delete attempt settled; `gone`: see `send`
---@param require_symlink boolean|nil  see `symlink_still_ok`'s doc comment
---@param still_ok (fun(asking: boolean?): boolean)?  see `send`
---@param tag Filetree.TrashUndo.Tag?  see `undo.record`
---@return nil
local function do_trash_impl(path, cb, require_symlink, still_ok, tag)
  if not symlink_still_ok(path, require_symlink) then
    cb(false)
    return
  end

  -- `conflict.exists` (not a bare filereadable/isdirectory check): a broken
  -- symlink is neither, yet is very much a path that needs trashing.
  if not conflict.exists(path) then
    notify.warn("path does not exist: " .. path)
    cb(false)
    return
  end

  if _cfg.dry_run then
    notify.info(
      "[dry-run] would " .. (is_permanent() and "permanently delete: " or "trash: ") .. path
    )
    -- No history entry: nothing was trashed, so there is nothing to restore.
    -- Recording one made `<leader>th` list deletes that never happened, and
    -- `U` on such an entry went looking for a file the Recycle Bin had never
    -- seen and failed with "Item not found" -- a dry-run leaving state behind
    -- for the rest of the session, which is the one thing it must not do.
    cb(true)
    return
  end

  -- Optional pre-trash backup via safety feature (arguably more useful in
  -- permanent mode than trash mode, since it is the only way back at all).
  if _cfg.use_safety then
    local ok_sf, safety = require("filetree.features").load("safety")
    if ok_sf and safety then pcall(safety.before_delete, path) end
  end

  if is_permanent() then
    if still_ok and not still_ok() then
      cb(false)
      return
    end
    require("filetree.features.fileops.trash.xdg").mounted_async(path, function(mounted)
      if mounted then
        notify.error(("Not deleted, %s: %s"):format(mounted, path))
        cb(false)
        return
      end
      -- the check of a large folder takes a while: asked again right before it goes
      if not symlink_still_ok(path, require_symlink) or (still_ok and not still_ok()) then
        cb(false)
        return
      end
      if not conflict.remove_existing(path) then
        notify.error("Delete failed: " .. path)
        cb(false)
        return
      end
      buffer.close_for_path(path)
      cb(true)
    end)
    return
  end

  local before = undo.before(path)
  send({ path }, function(results)
    local result = results[1]
    if not result.ok then
      if not result.skipped then
        notify.error("Trash failed: " .. (result.err or "unknown error"))
      end
      cb(false)
      return
    end
    if not result.gone then undo.record(path, before, tag) end
    buffer.close_for_path(path) -- close any buffer(s) for the now-deleted file
    cb(true, result.gone)
  end, require_symlink, still_ok)
end

---@internal
---`do_trash_impl` announcing itself on the `hooks_api` bus: `before_delete`, then
---`after_delete` with the outcome. A dry run deletes nothing, so it announces nothing.
---@param path string
---@param cb fun(ok: boolean, gone: boolean?)
---@param require_symlink boolean|nil
---@param still_ok (fun(asking: boolean?): boolean)?  see `send`
---@param tag Filetree.TrashUndo.Tag?  see `undo.record`
---@return nil
local function do_trash(path, cb, require_symlink, still_ok, tag)
  if _cfg.dry_run then return do_trash_impl(path, cb, require_symlink) end
  hooks.emit("before_delete", { path = path })
  do_trash_impl(path, function(ok, gone)
    hooks.emit("after_delete", { path = path, ok = ok })
    cb(ok, gone)
  end, require_symlink, still_ok, tag)
end

---Metadata lines for the confirm popup — reuses node_info's formatter so the
---popup shows the same Path/Size/Modified/Lines info as the `I` keymap.
---@param path string
---@return string[]
local function info_body(path)
  local ok, ni = require("filetree.features").load("node_info")
  if ok and ni and type(ni.info_lines) == "function" then
    local ok2, lines = pcall(ni.info_lines, path)
    if ok2 and type(lines) == "table" and #lines > 0 then return lines end
  end
  return { "  " .. path }
end

---@internal
---Why assets the document links to are not part of the delete, as the end of the question; nil when none stays.
---@param kept FiletreeAssetCandidate[]
---@return string?
local function stay_note(kept)
  if #kept == 0 then return nil end
  local linked, open = false, false
  for _, c in ipairs(kept) do
    if c.referenced_by and #c.referenced_by > 0 then
      linked = true
    else
      open = true
    end
  end
  local why = "not proven unused"
  if linked then
    why = open and "referenced elsewhere or not proven unused" or "referenced elsewhere"
  end
  return (" (%d asset%s: %s)"):format(#kept, #kept == 1 and " stays" or "s stay", why)
end

-- So many files are named in the question, the others counted.
local MAX_NAMED = 3

---@internal
---The files that go on referring to what is deleted, for the question; nil without one.
---@param files string[]|nil
---@param lower_bound boolean
---@return string?
local function staying_note(files, lower_bound)
  if not files or #files == 0 then return nil end
  local more = #files > MAX_NAMED and (" and %d more"):format(#files - MAX_NAMED) or ""
  return ("%s%d file%s still refer%s to it and will not be changed: %s%s"):format(
    lower_bound and "at least " or "",
    #files,
    #files == 1 and "" or "s",
    #files == 1 and "s" or "",
    table.concat(files, ", ", 1, math.min(#files, MAX_NAMED)),
    more
  )
end

---@internal
---Delete every approved asset through the same trash/undo path as the
---primary file (`do_trash`, defined above) — not a plain `fs_unlink` — so
---`:Filetree trash undo`/`U` can bring an asset back the same way it brings
---back the file that linked to it: each asset has its own history entry, in
---the group of that file, so one `U` brings all of them back.
---Sequential like `run_all`, for the same reason: parallel trashing would
---race the watcher-release dance `do_trash` does per path.
---A failed asset trash does not stop the rest of the batch (the other
---candidates are independent), but it must not be silently swallowed either
---— `done` still fires so the caller isn't left hanging, and the failure is
---surfaced via a single summary notify.
---Each asset is looked at again right before it goes: one that was rewritten, replaced or turned into
---a link since it was classified is left in place and named. The same when `U` has started on the group
---meanwhile: what is being brought back is not to lose more.
---@param candidates FiletreeAssetCandidate[]
---@param group integer?  see `undo.new_group`; nil in a dry run
---@param trashed fun(path: string, gone: boolean?)  Told of each asset that was deleted.
---@param done fun()
local function delete_assets(candidates, group, trashed, done)
  local i, failed = 0, 0
  local function step()
    i = i + 1
    if i > #candidates then
      if failed > 0 then notify.warn(string.format("%d asset(s) could not be trashed", failed)) end
      return done()
    end
    local candidate = candidates[i]
    local held = false -- left alone because the delete was undone, which is no failure
    do_trash(
      candidate.resolved,
      function(ok, gone)
        if ok then
          trashed(candidate.resolved, gone)
          -- it was with the trash program when `U` came: that restore could not know of it
          if group and not gone and undo.taken_back(group) then
            notify.warn(
              "Asset was already on its way to the trash, U brings it back: " .. candidate.resolved
            )
          end
        elseif not held then
          failed = failed + 1
        end
        step()
      end,
      nil,
      function(asking)
        if group and undo.taken_back(group) then
          held = true
          notify.warn("Asset left in place, the delete was undone: " .. candidate.resolved)
          return false
        end
        -- what only changed is asked about all the same; a yes is checked again
        if asking then return true end
        local same, why = refs.assets.unchanged(candidate)
        if not same then
          notify.warn(string.format("Asset left in place, %s: %s", why, candidate.resolved))
        end
        return same
      end,
      group and { group = group, role = "asset" } or nil
    )
  end
  step()
end

---Show the nice info+yes/no popup for a single path, THEN (once the user
---agrees) actually trash it and run any approved cleanup. When the file has
---incoming references, outgoing links to now-orphaned assets, or both, a
---chooser replaces the plain yes/no — one dialog for both directions rather
---than two separate popups.
---
---Unlike a rename, both scans have to finish *before* the dialog can be
---drawn — its text depends on what was found — so this waits for them
---rather than overlapping either with the delete itself. The two scans
---(incoming refs, outgoing assets) run concurrently with EACH OTHER, since
---neither depends on the other's result.
---@param path string
---@param cb fun(ok: boolean, gone: boolean?)  Whether `path` actually ended up trashed
---                            (declining, or the trash attempt itself
---                            failing, both report false).
---@param require_symlink boolean|nil  see `symlink_still_ok`'s doc comment
local function confirm_popup(path, cb, require_symlink)
  local name = vim.fn.fnamemodify(path, ":t")
  -- noted at the key press: the reference scans and the dialog can take as long as they like
  local still_asked = asked_about_check(path)
  local pending = 2
  local pressed = vim.uv.now()
  ---@type FiletreeRef[]?
  local incoming_refs
  -- The reference search could not see everything (cut short, or a file it could not read): the
  -- counts below are then a lower bound and say so.
  local refs_lower_bound = false
  -- which code goes on referring to it and what the search left out (`refs.for_delete`), said as part of
  -- the question
  ---@type string?
  local refs_note
  ---@param extra string?
  ---@return string?
  local function with_note(extra)
    if not refs_note then return extra end
    return (extra or "") .. " (" .. refs_note .. ")"
  end
  ---@param n integer
  ---@return string
  local function ref_count(n)
    return refs_lower_bound and ("at least " .. n) or tostring(n)
  end
  ---@type FiletreeAssetCandidate[]?
  local deletable_assets
  ---@type FiletreeAssetCandidate[]  assets that stay; shown in the checklist
  local kept_assets = {}
  local title_bar = is_permanent() and " Delete permanently " or " Trash "

  local function proceed()
    if pending > 0 or not incoming_refs or not deletable_assets then return end
    local unsaved = unsaved_note({ path })
    if unsaved then refs_note = refs_note and unsaved .. "; " .. refs_note or unsaved end

    vim.uv.update_time()
    local late = vim.uv.now() - pressed > LATE_MS
    local has_refs = #incoming_refs > 0
    local has_assets = #deletable_assets > 0

    if not has_refs and not has_assets then
      ui_confirm({
        title = title_bar,
        unprompted = late,
        body = info_body(path),
        question = confirm_question(path, with_note(stay_note(kept_assets))),
        on_choice = function(yes)
          if yes then
            do_trash(path, cb, require_symlink, still_asked)
          else
            cb(false)
          end
        end,
      })
      return
    end

    if has_refs then
      notify.info(
        refs.ui.summary(incoming_refs)
          .. ": "
          .. table.concat(refs.ui.unique_files(incoming_refs), ", ")
      )
    end
    if has_assets then
      notify.info(
        string.format(
          "%d orphaned asset(s) found: %s",
          #deletable_assets,
          table.concat(refs.assets.basenames(deletable_assets), ", ")
        )
      )
    end

    ---@internal
    ---Trash `path` itself FIRST, and only once that actually succeeded,
    ---rewrite `refs_to_apply` (if any) and delete the `assets` (if
    ---any). Primary-first, on purpose: an asset is only truly orphaned, and
    ---an incoming ref only truly dangling, once the file that made it so is
    ---actually gone — not merely approved for deletion. Doing cleanup before
    ---the primary trash was confirmed to have succeeded meant a failed trash
    ---(permission error, external process failure) could still leave assets
    ---deleted and refs rewritten out from under a file that was still sitting
    ---there, unchanged, pointing at them.
    ---@param refs_to_apply FiletreeRef[]
    ---@param assets FiletreeAssetCandidate[]
    ---@param done fun(ok: boolean, gone: boolean?)
    local function trash_then_cleanup(refs_to_apply, assets, done)
      -- the file and the assets that go with it are one delete for `U`
      local group = #assets > 0 and not _cfg.dry_run and undo.new_group() or nil
      local lost = {} -- deleted for good: there is nothing `U` could bring back
      local function trashed(deleted, gone)
        if not group or not (gone or is_permanent()) then return end
        lost[#lost + 1] = deleted
        if not is_permanent() then undo.note_lost(group, deleted) end
      end
      do_trash(path, function(ok, gone)
        if not ok then return done(false) end -- do_trash already notified the error
        trashed(path, gone)
        local function after_refs()
          if #assets > 0 then
            delete_assets(assets, group, trashed, function()
              if #lost > 0 then
                local names = vim.tbl_map(function(p)
                  return (require("filetree.util.path").relative(p):gsub("%c", "?"))
                end, lost)
                notify.warn("Deleted for good, U cannot bring back: " .. table.concat(names, ", "))
              end
              done(true, gone)
            end)
          else
            done(true, gone)
          end
        end
        -- dry-run means "log the plan, change nothing" -- and a reference
        -- rewrite is a change to OTHER people's files, which a dry-run of a
        -- delete has even less business making than the delete itself. Both
        -- other halves (the trash, each cascaded asset) already route through
        -- do_trash and log instead of acting; this one used to fall straight
        -- through and really write REF! into every referencing file.
        if _cfg.dry_run and #refs_to_apply > 0 then
          notify.info(string.format("[dry-run] would mark %d reference(s) REF!", #refs_to_apply))
          after_refs()
        elseif #refs_to_apply > 0 then
          -- Hand the rewrite's undo token to the trash history entry this
          -- delete just created, so `U` puts the `REF!` markers back together
          -- with the file instead of restoring a file every link still calls
          -- broken.
          --
          -- Marked pending BEFORE the rewrite starts, not after: above
          -- APPLY_CHUNK_SIZE referencing files, refs.apply.run chunks the
          -- rewrite across several event-loop ticks, and nothing stops `U`
          -- from firing (and removing this delete's history entry) during
          -- that yield -- without this, attach_refs below would silently
          -- find nothing to attach the finished rewrite's undo token to.
          -- Not marked for a permanent delete, nor for one that had no trash: it never gets a history entry
          -- in the first place (see do_trash), so there is nothing to race.
          local entry = not is_permanent() and not gone
          if entry then undo.mark_refs_pending(path) end
          refs.apply.run(
            refs_to_apply,
            { label = "delete: " .. name },
            function(applied, _, undo_id)
              if not gone then undo.attach_refs(path, undo_id, applied) end
              after_refs()
            end
          )
        else
          after_refs()
        end
      end, require_symlink, still_asked, group and { group = group, role = "primary" } or nil)
    end

    ---@internal
    ---`trash_then_cleanup`, after the word was typed where it deletes assets for good: no `U`, and more than the
    ---one file that was asked about. As for "Delete all at once".
    ---@param refs_to_apply FiletreeRef[]
    ---@param assets FiletreeAssetCandidate[]
    local function delete_with(refs_to_apply, assets)
      if not is_permanent() or _cfg.dry_run or #assets == 0 then
        return trash_then_cleanup(refs_to_apply, assets, cb)
      end
      confirm_typed(
        ("Delete %s and %d asset(s) for good? U cannot bring them back."):format(
          (name:gsub("%c", "?")),
          #assets
        ),
        "delete",
        function(yes)
          if yes then
            trash_then_cleanup(refs_to_apply, assets, cb)
          else
            cb(false)
          end
        end
      )
    end

    -- `refs.on_delete = "auto"` means "don't ask about the cleanup specifics"
    -- -- not "don't ask about the delete". So the ordinary confirmation still
    -- runs, and the cleanup happens only once it came back yes: a cancelled
    -- delete must not leave blanked-out links or half-deleted assets behind.
    --
    -- refs.on_delete and refs.outgoing_assets.on_delete are independent
    -- switches (step 4's config block) -- a direction that found nothing
    -- (has_refs/has_assets false) never gets a say, and between the two that
    -- did, "ask" from either wins over "auto" from the other: auto-applying
    -- a change the user asked to be asked about is the wrong default to err
    -- toward. A dialog that independently offers/withholds each direction
    -- (rather than "ask" promoting the WHOLE thing to asking) would need two
    -- separate toggles, not one chooser -- a real follow-up, not this step.
    local ref_wants_ask = has_refs and refs.mode("delete") == "ask"
    local asset_wants_ask = has_assets and refs.outgoing_assets_mode() == "ask"
    -- Whether "Inspect first" leads to the checklist of the assets; "auto" means they are not asked about.
    local has_list = refs.outgoing_assets_mode() == "ask" and (has_assets or #kept_assets > 0)

    ---@internal
    ---The checklist of the assets, where there is one; then the delete with what stayed ticked.
    ---@param refs_to_apply FiletreeRef[]
    local function inspect_assets(refs_to_apply)
      if not has_list then return delete_with(refs_to_apply, deletable_assets) end
      asset_picker.open({
        doc = path,
        assets = deletable_assets,
        kept = kept_assets,
        permanent = is_permanent(),
        on_confirm = function(chosen)
          delete_with(refs_to_apply, chosen)
        end,
        on_back = function()
          confirm_popup(path, cb, require_symlink)
        end,
        on_cancel = function()
          cb(false)
        end,
      })
    end

    if not ref_wants_ask and not asset_wants_ask then
      local parts = {}
      if has_refs then
        parts[#parts + 1] =
          string.format("%s ref(s) will be marked REF!", ref_count(#incoming_refs))
      end
      if has_assets then
        parts[#parts + 1] = string.format("%d asset(s) will be deleted", #deletable_assets)
      end
      ui_confirm({
        title = title_bar,
        unprompted = late,
        body = info_body(path),
        question = confirm_question(
          path,
          with_note(string.format(" (%s)", table.concat(parts, "; ")))
        ),
        on_choice = function(yes)
          if yes then
            delete_with(incoming_refs, deletable_assets)
          else
            cb(false)
          end
        end,
      })
      return
    end

    local title_parts = {}
    if has_refs then
      title_parts[#title_parts + 1] = string.format("%s ref(s)", ref_count(#incoming_refs))
    end
    if has_assets then
      title_parts[#title_parts + 1] = string.format("%d asset(s)", #deletable_assets)
    end
    local title = string.format(
      "%s %s (%s found)",
      is_permanent() and "Delete permanently" or "Trash",
      name,
      table.concat(title_parts, ", ")
    )
    if refs_note then title = title .. " - " .. refs_note end

    -- Labels adapt to what was actually found, rather than a fixed fifth
    -- branch, so a ref-only or asset-only delete keeps reading exactly like
    -- it did before this feature existed.
    local delete_label = "Delete + remove refs"
    if has_refs and has_assets then
      delete_label = "Delete + clean up refs & assets"
    elseif has_assets then
      delete_label = "Delete + remove assets"
    end
    -- for good, the button says what goes and that it goes for good
    if is_permanent() and has_assets then
      delete_label = ("Delete file + %d asset(s) permanently"):format(#deletable_assets)
    end
    local keep_label = "Delete, keep refs"
    if has_refs and has_assets then
      keep_label = "Delete, keep refs & assets"
    elseif has_assets then
      keep_label = "Delete, keep assets"
    end

    -- "Inspect first" walks through what there is to pick from: the incoming refs, then the assets.
    local options = { delete_label }
    if has_refs or has_list then options[#options + 1] = "Inspect first" end
    options[#options + 1] = keep_label
    options[#options + 1] = "Cancel"

    confirm_choice(title, options, function(choice)
      if choice == delete_label then
        delete_with(incoming_refs, deletable_assets)
      elseif choice == "Inspect first" then
        if not has_refs then return inspect_assets(incoming_refs) end
        local assets_note = ""
        if has_list then
          assets_note = " (the assets come next)"
        elseif has_assets then
          assets_note = string.format(" (%d asset(s) will also be cleaned up)", #deletable_assets)
        end
        refs_picker.pick(
          incoming_refs,
          {
            prefer = refs.config().picker,
            title = "References to " .. name .. assets_note,
          },
          function(selected)
            -- Selecting zero refs to update still goes on to the assets: which refs are rewritten says
            -- nothing about them.
            if not has_list and not (is_permanent() and has_assets) then
              return trash_then_cleanup(selected, deletable_assets, cb)
            end
            -- later: the picker is still closing its own windows
            vim.schedule(function()
              inspect_assets(selected)
            end)
          end,
          function()
            confirm_popup(path, cb, require_symlink)
          end -- Esc/cancel -> back to this same chooser
        )
      elseif choice == keep_label then
        do_trash(path, cb, require_symlink, still_asked)
      else
        cb(false)
      end
    end, { unprompted = true, default = #options }) -- its buttons begin with "Delete", and `dd` is quickly typed
  end

  local function search()
    refs.for_delete({ path }, nil, function(found, lower_bound, note, staying)
      local named = staying_note(staying, lower_bound)
      refs_note = named and note and named .. "; " .. note or named or note
      incoming_refs = found
      refs_lower_bound = lower_bound == true
      pending = pending - 1
      proceed()
    end)

    refs.outgoing_assets(path, nil, function(candidates)
      -- what is kept back, the engine has said by now (`assets.report_kept`)
      deletable_assets, kept_assets = refs.assets.split(candidates)
      pending = pending - 1
      proceed()
    end)
  end

  -- Without a reference search the delete needs no project root (the assets one waits by itself).
  if not refs.active("delete") then return search() end

  -- In a slow folder the root of the project is not known at once, and a search under its stand-in
  -- would miss the links from the rest of the project: the delete waits, and is called off when the
  -- root stays unknown.
  settled.run({ path }, function(known)
    if not known then
      notify.warn("Nothing was deleted: a folder of this project does not answer. Try again later")
      return cb(false)
    end
    search()
  end, "A folder of this project answers slowly: the delete is asked once the project is known")
end

---Finalize a batch: clear marks + refresh the tree once (only when something was
---actually deleted), and report a single summary.
---@param ok_count integer
---@param total integer
---@param cancelled integer
---@param gone integer?  see `summary_line`
local function finalize(ok_count, total, cancelled, gone)
  if ok_count > 0 then
    local ok_m, marks = require("filetree.features").load("marks")
    if ok_m and marks then pcall(marks.clear_all) end
    require("filetree.util.changed").refresh(_adapter)
  end
  local parts = { summary_line(ok_count, total, gone) }
  if cancelled > 0 then parts[#parts + 1] = string.format("(%d skipped)", cancelled) end
  notify.info(table.concat(parts, " "))
end

---@internal
---Split `paths` into what has to be sent to the trash and what goes along inside one of those: a
---marked file in a marked folder. Sent on its own it only fails or, recorded as a delete of its own,
---is an entry `U` can never bring back and never gets past. A link is no folder here: what is seen
---through it lies elsewhere.
---@param paths string[]
---@return string[] sent
---@return table<string, string> along  path → the sent path it lies in
local function split_nested(paths)
  local slashify = require("filetree.util.path").slashify
  -- prefix (with its "/") → the first folder of `paths` that has it
  local folders = {}
  for _, p in ipairs(paths) do
    if vim.fn.isdirectory(p) == 1 and not symlink_util.is_link(p) then
      local prefix = slashify(p):gsub("/+$", "") .. "/"
      folders[prefix] = folders[prefix] or p
    end
  end
  local sent, along = {}, {}
  for _, p in ipairs(paths) do
    -- Look up the prefixes of `p`, not the folders one by one: thousands of marks would cost millions of
    -- comparisons. The shortest one first, that is the outermost folder: it is the one that is sent.
    local spelled, outer = slashify(p), nil
    local at = spelled:find("/", 1, true)
    while at and at < #spelled do
      outer = folders[spelled:sub(1, at)]
      if outer then break end
      at = spelled:find("/", at + 1, true)
    end
    if outer then
      along[p] = outer
    else
      sent[#sent + 1] = p
    end
  end
  return sent, along
end

---@internal
---Same contract/outcome as `run_all` below, for the case batching actually
---helps: real trash mode (not dry-run — nothing external to batch there),
---more than one path (a lone path gains nothing from building and parsing a
---batch script it still has to pay for). Permanent mode never reaches this
---either — `run_all` keeps it on the per-path chain, same as dry-run.
---
---Existence checks still happen per path up front (a stale mark pointing at
---an already-deleted file — exactly what produced the confusing "path does
---not exist" warnings in the original bug report — must not be sent to
---`trash_platform.send_batch` at all), and safety-backup/undo/buffer-close
---bookkeeping still runs per path, just once the whole batch has settled
---rather than interleaved between individual OS calls.
---
---Also where a `require_symlink` re-check lands for this route: unlike the
---per-path chain below, this never calls `do_trash` (that's the point
---of batching), so it needs the exact same `symlink_still_ok` guard inline
---— a path dropped here is simply excluded from `existing`, same as one
---that no longer exists.
---@param paths string[]
---@param require_symlink boolean|nil  see `symlink_still_ok`'s doc comment
local function run_all_batched(paths, require_symlink)
  local prog = progress.create({ title = "[filetree.trash]" })

  local existing = {}
  for _, p in ipairs(paths) do
    if not conflict.exists(p) then
      notify.warn("path does not exist: " .. p)
    elseif symlink_still_ok(p, require_symlink) then
      existing[#existing + 1] = p
    end
  end
  local along
  existing, along = split_nested(existing)

  if _cfg.use_safety then
    local ok_sf, safety = require("filetree.features").load("safety")
    if ok_sf and safety then
      for _, p in ipairs(existing) do
        pcall(safety.before_delete, p)
      end
    end
  end

  for _, p in ipairs(existing) do
    hooks.emit("before_delete", { path = p })
  end

  if prog then
    prog:update({ text = string.format("%d item(s)", #existing), current = 0, total = #existing })
  end
  local before = vim.tbl_map(undo.before, existing) --[=[@as Filetree.TrashUndo.Before[]]=]
  send(existing, function(results)
    local ok_count, gone = 0, 0
    local folders_of_buffers = {} -- for `close_for_path`, filled now that everything is gone
    for i, p in ipairs(existing) do
      local result = results[i]
      local deleted = result and result.ok
      hooks.emit("after_delete", { path = p, ok = deleted == true })
      if deleted then
        local count = 1
        for _, outer in pairs(along) do
          if outer == p then count = count + 1 end
        end
        ok_count = ok_count + count
        if result.gone then
          gone = gone + count
        else
          undo.record(p, before[i])
        end
        buffer.close_for_path(p, folders_of_buffers)
      else
        notify.error(
          "Trash failed: " .. ((result and result.err) or "unknown error") .. " (" .. p .. ")"
        )
      end
    end
    if prog then prog:finish(summary_line(ok_count, #paths, gone)) end
    finalize(ok_count, #paths, 0, gone)
  end, require_symlink)
end

---Delete every path with no further prompting (the "all" decision).
---@param paths string[]
---@param require_symlink boolean|nil  see `symlink_still_ok`'s doc comment
---@param checks table<string, fun(): boolean>?  by path, see `asked_about_check`
local function run_all(paths, require_symlink, checks)
  -- Batching only helps the one thing that's actually slow: spawning a
  -- fresh OS trash process per path (see platform.lua's run_windows_batch).
  -- Permanent delete and dry-run never do that — do_trash short-circuits
  -- before ever touching trash_platform for either — so both, along with
  -- the trivial single-path case, keep the existing per-path chain below.
  if not is_permanent() and not _cfg.dry_run and #paths > 1 then
    return run_all_batched(paths, require_symlink)
  end

  local prog = progress.create({ title = "[filetree.trash]" })
  local ok_count, gone_count = 0, 0

  -- do_trash() is asynchronous now, so the batch is a chain rather than a
  -- `for` loop: each path starts the next one from its own callback. Strictly
  -- sequential on purpose - trashing in parallel would race the watcher
  -- release/handle-close dance do_trash performs per path, and the progress
  -- indicator would no longer describe one identifiable file.
  local i = 0
  local function step()
    -- a loop while the answers come at once: thousands of marks must not be a chain of calls
    while i < #paths do
      i = i + 1
      if prog then
        prog:update({ text = vim.fn.fnamemodify(paths[i], ":t"), current = i - 1, total = #paths })
      end
      local answered, waiting = false, false
      do_trash(paths[i], function(ok, gone)
        if ok then ok_count = ok_count + 1 end
        if gone then gone_count = gone_count + 1 end
        answered = true
        if waiting then step() end
      end, require_symlink, checks and checks[paths[i]])
      if not answered then
        waiting = true
        return
      end
    end
    if prog then prog:finish(summary_line(ok_count, #paths, gone_count)) end
    finalize(ok_count, #paths, 0, gone_count)
  end
  step()
end

---Delete each path after its own info+yes/no popup (the "individual" decision).
---Async, chained one popup at a time so the flow stays modal-feeling.
---@param paths string[]
---@param require_symlink boolean|nil  see `symlink_still_ok`'s doc comment
local function run_individual(paths, require_symlink)
  local prog = progress.create({ title = "[filetree.trash]" })
  local ok_count, cancelled, gone_count = 0, 0, 0
  local i = 0
  local function step()
    i = i + 1
    if i > #paths then
      if prog then prog:finish(summary_line(ok_count, #paths, gone_count)) end
      finalize(ok_count, #paths, cancelled, gone_count)
      return
    end
    if prog then
      prog:update({ text = vim.fn.fnamemodify(paths[i], ":t"), current = i - 1, total = #paths })
    end
    -- confirm_popup now owns the actual trash attempt (see its own doc
    -- comment) — a `false` here covers both "declined" and "trash failed"
    -- (do_trash already showed a specific error notify for the latter), so
    -- both fold into the same `cancelled`/"skipped" tally.
    confirm_popup(paths[i], function(ok, gone)
      if gone then gone_count = gone_count + 1 end
      if ok then
        ok_count = ok_count + 1
      else
        cancelled = cancelled + 1
      end
      step()
    end, require_symlink)
  end
  step()
end

-- ── Public API ────────────────────────────────────────────────────────────────

---Send the given path to the system trash (single-path API; confirms when the
---feature's `confirm` is on). Kept for direct/programmatic callers and the
---command dispatcher; the interactive `d` keymap goes through delete_current.
---BREAKING (async conversion): this no longer returns the outcome. Trashing
---goes through an external process, which is now spawned asynchronously, so the
---result is only known later - pass `on_done` to observe it.
---@param path string  Absolute path of the file or directory.
---@param on_done fun(ok: boolean)|nil  invoked once the trash attempt settled
---@param require_symlink boolean|nil  see `symlink_still_ok`'s doc comment
---@return nil
function M.delete(path, on_done, require_symlink)
  local function done(ok)
    if on_done then on_done(ok) end
  end

  if not _cfg.enabled then
    notify.warn("trash feature is disabled")
    return done(false)
  end
  -- `conflict.exists` (not a bare filereadable/isdirectory check): a broken
  -- symlink is neither, yet is very much a path that needs trashing.
  if not conflict.exists(path) then
    notify.warn("path does not exist: " .. path)
    return done(false)
  end
  local still_asked = _cfg.confirm and asked_about_check(path) or nil
  if _cfg.confirm and not confirm(path) then return done(false) end
  do_trash(path, function(ok)
    if ok then require("filetree.util.changed").refresh(_adapter) end
    done(ok)
  end, require_symlink, still_asked)
end

---Collect the paths to trash: all marked nodes if any are marked, else the
---node under the cursor. Does NOT clear marks (that happens after a successful
---delete, so a cancelled operation leaves the marks intact).
---@return string[]
local function gather_paths()
  local ok_m, marks = require("filetree.features").load("marks")
  if ok_m and marks and marks.count() > 0 then return marks.get_marked() end
  local node = _adapter and _adapter.get_current_node()
  return (node and node.path) and { node.path } or {}
end

---Trash the current node, or all marked nodes if any are marked.
---
--- - `confirm = false`: delete everything straight away, no prompt.
--- - a single item: one info+yes/no popup (util.confirm — a small float with the
---   file's metadata, not the native "more" prompt).
--- - multiple items: one batch chooser (hover_select float) offering
---   "delete all at once", "confirm each individually", or "cancel" — instead
---   of asking once per file. "individual" then shows the info popup per file.
---@param opts { paths?: string[], require_symlink?: boolean }|nil  `paths`
---  overrides `gather_paths()` — for a caller that has already picked (and
---  filtered) its own path set, e.g. `:Filetree symlink delete` restricting
---  a marks-or-cursor batch down to just the symlinks in it. `require_symlink`
---  additionally re-verifies each path is STILL a symlink right before it is
---  actually acted on (see `symlink_still_ok`'s doc comment) — every route
---  below (single-item popup, "delete all at once" whether batched or not,
---  "confirm individually") passes it straight through, so there is no route
---  through this function that skips the re-check once asked for. Everything
---  else (confirm, the batch chooser, undo, refresh) still goes through the
---  exact same path as `d`.
function M.delete_current(opts)
  if not _adapter then return end
  opts = opts or {}

  local paths = opts.paths or gather_paths()
  if #paths == 0 then
    notify.warn("No node selected")
    return
  end

  -- No confirmation configured → just delete everything.
  if not _cfg.confirm then
    run_all(paths, opts.require_symlink)
    return
  end

  -- Single item → the nice info+yes/no popup. confirm_popup performs the
  -- actual trash itself (see its own doc comment), so this only reports the
  -- outcome — it does not hand off to run_all.
  if #paths == 1 then
    confirm_popup(paths[1], function(ok, gone)
      if ok then finalize(1, 1, 0, gone and 1 or 0) end
    end, opts.require_symlink)
    return
  end

  -- Multiple items → one chooser for the whole set (h/l to move, <CR> to
  -- pick, <Esc>/q to cancel). `unprompted`: a second `d` pressed too quickly
  -- must not answer it.
  local checks = {} ---@type table<string, fun(): boolean>
  for _, p in ipairs(paths) do
    checks[p] = asked_about_check(p)
  end
  local unsaved = unsaved_note(paths)
  confirm_choice(
    string.format(
      is_permanent() and "Permanently delete %d items (cannot be undone)"
        or "Move %d items to trash",
      #paths
    )
      .. '\n"Delete all at once" does not check references.'
      .. (unsaved and "\n" .. unsaved:gsub("^u", "U") .. "." or ""),
    { "Delete all at once", "Confirm individually", "Cancel" },
    function(choice)
      if choice == "Confirm individually" then
        run_individual(paths, opts.require_symlink)
      elseif choice == "Delete all at once" then
        -- no `U` and no second look at the single items: this one has to be typed
        if is_permanent() and not _cfg.dry_run then
          confirm_typed(
            ("Delete %d items for good? U cannot bring them back."):format(#paths),
            "delete",
            function(yes)
              if yes then run_all(paths, opts.require_symlink, checks) end
            end
          )
        else
          run_all(paths, opts.require_symlink)
        end
      end
      -- "Cancel" or nil (dismissed) → do nothing, marks stay.
    end,
    { unprompted = true, default = 3 }
  )
end

---Restore the last delete, in the background (the system's trash program can take seconds): one item, or a
---document with its assets. Whatever is back, the tree shows it. `cb(ok, err, entry, restored)` follows the
---outcome; `restored` is what came back.
---@param cb? Filetree.TrashUndo.Done
function M.undo_last(cb)
  undo.restore_last(function(ok, err, entry, restored)
    restored = restored or (ok and entry and { entry }) or {}
    if #restored > 0 then
      local changed = require("filetree.util.changed")
      for _, item in ipairs(restored) do
        changed.emit("create", nil, item.original_path)
      end
      changed.refresh(_adapter)
    end
    -- a keymap may hand its rhs an argument of its own: only a function is a callback
    if type(cb) == "function" then cb(ok, err, entry, restored) end
  end)
end

---Show the in-session trash history.
function M.show_history()
  undo.show_history()
end

---Toggle dry-run mode.
function M.toggle_dry_run()
  _cfg.dry_run = not _cfg.dry_run
  notify.info("dry-run: " .. (_cfg.dry_run and "ON" or "OFF"))
end

---Return true when the current platform has a supported trash backend.
---@return boolean
function M.available()
  return trash_platform.available()
end

---@param config FiletreeTrashConfig
---@param adapter FiletreeAdapter
function M.setup(config, adapter)
  if not config.enabled then return end
  _cfg = vim.tbl_deep_extend("force", vim.deepcopy(DEFAULTS), config)
  _adapter = adapter

  if not trash_platform.available() then
    notify.warn("No trash backend found on this platform. Feature disabled.")
    _cfg.enabled = false
    return
  end

  bind.bind("trash", _cfg, {
    { name = "trash", field = "keymap", rhs = M.delete_current, desc = "trash current node" },
    { name = "undo", field = "keymap_undo", rhs = M.undo_last, desc = "undo last trash" },
    {
      name = "history",
      field = "keymap_history",
      rhs = M.show_history,
      desc = "show trash history",
    },
  })
end

function M.teardown()
  require("filetree.features.fileops.trash.xdg").cancel_checks()
  _adapter = nil
  _cfg.enabled = false
end

return M
