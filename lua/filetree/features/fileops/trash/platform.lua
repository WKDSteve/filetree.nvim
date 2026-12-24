---@module 'filetree.features.fileops.trash.platform'
---@brief Platform-specific "send to trash" implementations.

local platform = require("filetree.util.platform")
local recycle_bin = require("lib.nvim.fs.trash.recycle_bin")

local M = {}

---@class TrashResult
---@field ok boolean
---@field err string?
---@field path string?   Where the item lies, when it was not deleted and had to be moved.
---@field no_trash Lib.Fs.Trash.NoTrash?  Windows only: it is still there for want of a bin.

---@internal
---Run `argv` without blocking the UI thread and hand the outcome to `cb`.
---
---Every backend below used to go through `lib.nvim.cross.run_argv.run_blocking`
---(and, for the AppleScript fallback, `os.execute`), all of which block the
---editor until the external process exits. On Windows that process is
---PowerShell, whose startup alone costs several hundred milliseconds -- so
---every single `d` in the tree froze Neovim, multiplied by the number of
---marked nodes in a batch. vim.system() reports back via callback instead.
---@param argv string[]
---@param err_msg string  message for a non-zero exit
---@param cb fun(result: TrashResult)
---@param timeout_ms integer?  Kill the process after this long (a non-zero exit like any other).
local function run(argv, err_msg, cb, timeout_ms)
  if not vim.system then
    -- Neovim < 0.10: no async process API. Keep the old blocking behaviour
    -- rather than failing outright.
    local ok = require("lib.nvim.cross.run_argv").run_blocking(argv)
    cb({ ok = ok, err = not ok and err_msg or nil })
    return
  end

  -- vim.system throws when the program cannot be started (ENOENT): without the
  -- pcall the error escaped and `cb` never ran, so the delete hung.
  local started, spawn_err = pcall(
    vim.system,
    argv,
    { text = true, timeout = timeout_ms },
    function(res)
      -- vim.system callbacks run off the main loop; every caller of `cb` goes on
      -- to touch buffers, notify and the tree adapter.
      vim.schedule(function()
        -- a process a signal ended is `code = 0, signal = N`: it has not trashed anything for sure
        local ok = res.code == 0 and (res.signal or 0) == 0
        cb({ ok = ok, err = not ok and err_msg or nil, code = res.code })
      end)
    end
  )
  if not started then
    vim.schedule(function()
      cb({
        ok = false,
        err = ("%s: %s could not be started (%s)"):format(err_msg, argv[1], spawn_err),
      })
    end)
  end
end

---@internal
---Same existence check as `filetree.util.conflict.exists`, duplicated
---rather than required: platform.lua only reasons about OS trash
---mechanics and stays a leaf module with no sibling-util dependency; a
---bare `filereadable`/`isdirectory` pair would miss a broken symlink (which
---is neither, yet very much still an entry on disk).
---@param path string
---@return boolean
local function path_exists(path)
  if vim.fn.filereadable(path) == 1 or vim.fn.isdirectory(path) == 1 then return true end
  return (vim.uv or vim.loop).fs_lstat(path) ~= nil
end

---@internal
---Escape `s` for embedding in an AppleScript double-quoted string literal.
---
---Order matters: the backslash first, or the escapes added for `"` are
---themselves re-escaped and the result is wrong in the other direction.
---@param s string
---@return string
local function applescript_string(s)
  return (s:gsub("\\", "\\\\"):gsub('"', '\\"'))
end

-- ── macOS ─────────────────────────────────────────────────────────────────────

---@internal
---How long Finder gets for one item. Without a limit a read-only parent folder left the batch
---without an answer (over 60 s on a CI runner, run 41897486830), and the same "nobody can answer"
---stall is what the Windows batch was fixed for. Why Finder stalls there is unverified.
local FINDER_ITEM_TIMEOUT_S = 30

---@internal
---The outer limit for `count` items, should Finder not honour its own: osascript is killed then.
---@param count integer
---@return integer ms
local function finder_kill_ms(count)
  return (count * FINDER_ITEM_TIMEOUT_S + 10) * 1000
end

---@internal
---osascript's arguments for a script of `body` lines inside Finder's tell block.
---@param body string[]
---@return string[] argv
local function finder_argv(body)
  local argv = {
    "osascript",
    "-e",
    ("with timeout of %d seconds"):format(FINDER_ITEM_TIMEOUT_S),
    "-e",
    'tell application "Finder"',
  }
  for _, line in ipairs(body) do
    argv[#argv + 1] = "-e"
    argv[#argv + 1] = line
  end
  vim.list_extend(argv, { "-e", "end tell", "-e", "end timeout" })
  return argv
end

---@param path string
---@param cb fun(result: TrashResult)
local function trash_mac(path, cb)
  -- `trash` CLI (brew install trash) preferred; AppleScript fallback
  if vim.fn.executable("trash") == 1 then
    run({ "trash", path }, "trash CLI failed", cb)
    return
  end
  -- AppleScript fallback. This used to be an os.execute() shell string; as an
  -- argv list osascript gets the script as one argument and no shell is
  -- involved, so the path no longer has to survive shell quoting.
  --
  -- It does still have to survive *AppleScript* quoting, and the backslash has
  -- to be escaped before the quote, not after. AppleScript escapes with `\`
  -- like C does, so escaping only `"` leaves a path ending in a backslash
  -- reading as `\\"` -- a literal backslash followed by a quote that closes
  -- the string early. Everything after it is then AppleScript source, and
  -- `do shell script` is one word away. Both characters are legal in a macOS
  -- filename, so a crafted name in a cloned repo is enough.
  run(
    finder_argv({ string.format('delete POSIX file "%s"', applescript_string(path)) }),
    "AppleScript trash failed",
    cb,
    finder_kill_ms(1)
  )
end

---@internal
---One process for the whole batch, as for the Recycle Bin: the
---`trash` CLI takes every path in one call and carries on past one it cannot
---move. Finder's `delete {file1, file2, ...}` does not: a locked file aborts the
---whole list and the others stay (run 41897486830). So its script has one
---`delete` per item, each in its own `try`, still in a single process.
---
---Neither backend reports which individual path failed, so this checks
---existence afterward instead -- mirrors the pre-flight `conflict.exists` the
---caller already ran, and is the one outcome that means the same thing
---regardless of which backend (or its locale/version) produced it.
---@param paths string[]
---@param cb fun(results: TrashResult[])  one result per input path, same order.
local function run_mac_batch(paths, cb)
  local function finish(err_msg)
    local results = {}
    for i, p in ipairs(paths) do
      -- The `try`s let osascript exit 0 although an item stayed: there is no err_msg then.
      local err = err_msg or "still there after the trash call"
      results[i] = path_exists(p) and { ok = false, err = err } or { ok = true }
    end
    cb(results)
  end

  if vim.fn.executable("trash") == 1 then
    local argv = { "trash" }
    for _, p in ipairs(paths) do
      argv[#argv + 1] = p
    end
    run(argv, "trash CLI failed", function(result)
      finish(result.err)
    end)
    return
  end

  local body = {}
  for _, p in ipairs(paths) do
    vim.list_extend(body, {
      "try",
      string.format('delete POSIX file "%s"', applescript_string(p)),
      "end try",
    })
  end
  run(finder_argv(body), "AppleScript trash failed", function(result)
    finish(result.err)
  end, finder_kill_ms(#paths))
end

-- ── Linux ─────────────────────────────────────────────────────────────────────

---@param path string
---@param cb fun(result: TrashResult)
local function trash_linux(path, cb)
  -- Prefer gio (most widely available on modern desktops)
  if vim.fn.executable("gio") == 1 then
    run({ "gio", "trash", path }, "gio trash failed", cb)
    return
  end
  -- trash-cli fallback
  if vim.fn.executable("trash-put") == 1 then
    run({ "trash-put", path }, "trash-put failed", cb)
    return
  end
  -- Manual: move to XDG Trash
  M._xdg_batch({ path }, function(results)
    cb(results[1])
  end)
end

---@internal
---The XDG trash without a tool: each item gets its record first (`xdg.reserve`), as the specification asks for. The
---record is what `U` and every file manager find the item's old place by; without one, only its name was left, and an
---item of the same name from another folder was overwritten in the trash.
---
---One `mv` for all items that keep their name there; an item whose name is taken gets a new one and its own `mv`.
---@param paths string[]
---@param cb fun(results: TrashResult[])
function M._xdg_batch(paths, cb)
  local xdg = require("filetree.features.fileops.trash.xdg")
  local results, items = {}, {}
  local jobs = {} ---@type string[][]
  local together = { "mv" }
  for i, p in ipairs(paths) do
    local source = #p > 1 and (p:gsub("/+$", "")) or p
    local item, err = xdg.reserve(source)
    if not item then
      results[i] = { ok = false, err = "no trash record: " .. tostring(err) }
    else
      items[i] = item
      if item.stem == vim.fn.fnamemodify(source, ":t") then
        together[#together + 1] = source
      else
        jobs[#jobs + 1] = { "mv", source, item.file }
      end
    end
  end
  if #together > 1 then
    together[#together + 1] = xdg.dir() .. "/files"
    table.insert(jobs, 1, together)
  end

  local n, failed = 0, nil
  local function step()
    n = n + 1
    if jobs[n] then
      return run(jobs[n], "mv to XDG Trash failed", function(result)
        failed = failed or result.err
        step()
      end)
    end
    for i, p in ipairs(paths) do
      if items[i] then
        local gone = not path_exists(p)
        results[i] = { ok = gone, err = not gone and (failed or "still there after mv") or nil }
        if not gone then pcall(vim.fn.delete, items[i].info) end
      end
    end
    cb(results)
  end
  step()
end

---@internal
---One process for the whole batch: `gio trash`, `trash-put` and `mv` (into
---a directory destination) all already accept multiple source paths in a
---single invocation, same as `run_mac_batch`'s reasoning -- no
---generated-script trick needed here either. Per-path outcome is
---determined the same way too: check existence afterward rather than
---trying to attribute one shared exit code across several paths.
---@param paths string[]
---@param cb fun(results: TrashResult[])  one result per input path, same order.
local function run_linux_batch(paths, cb)
  local function finish(err_msg)
    local results = {}
    for i, p in ipairs(paths) do
      results[i] = path_exists(p) and { ok = false, err = err_msg } or { ok = true }
    end
    cb(results)
  end

  local argv, err_msg
  if vim.fn.executable("gio") == 1 then
    argv, err_msg = { "gio", "trash" }, "gio trash failed"
  elseif vim.fn.executable("trash-put") == 1 then
    argv, err_msg = { "trash-put" }, "trash-put failed"
  end

  if argv then
    for _, p in ipairs(paths) do
      argv[#argv + 1] = p
    end
    run(argv, err_msg, function(result)
      finish(result.err)
    end)
    return
  end

  -- Manual XDG fallback
  M._xdg_batch(paths, cb)
end

-- ── Dispatch ──────────────────────────────────────────────────────────────────

---Whether a path seen from WSL lives on a Windows drive (automounted below /mnt/<letter>). Only
---there the Windows recycle bin applies: a file of the Linux file system reaches Windows as
---a `wsl.localhost` UNC path, a network path, which has no recycle bin, so "send to recycle bin" deletes it
---for good.
---@param path string
---@return boolean
function M.wsl_windows_side(path)
  return path:match("^/mnt/%a/") ~= nil or path:match("^/mnt/%a$") ~= nil
end

---Send a file or directory to the system trash.
---
---Asynchronous: the result arrives through `cb`, never as a return value.
---
---Windows, also a Windows drive seen from WSL: lib.nvim's `fs.trash.recycle_bin`. It deletes nothing for good; an
---item without a Recycle Bin stays, with `no_trash` in its result. Every other system trash refuses what it cannot take.
---@param path string  Absolute path.
---@param cb fun(result: TrashResult)
---@param timeout_ms integer?  Windows only: end the program after this long.
---@return nil
function M.send(path, cb, timeout_ms)
  if recycle_bin.handles(path) then
    return recycle_bin.send({ path }, function(results)
      cb(results[1])
    end, { timeout_ms = timeout_ms })
  end
  if platform.is_mac() then return trash_mac(path, cb) end
  return trash_linux(path, cb)
end

---Send several paths to trash in as few external processes as possible: one for the Recycle Bin, one on macOS
---(`run_mac_batch`), one on Linux (`run_linux_batch`).
---@param paths string[]
---@param cb fun(results: TrashResult[])  one result per input path, same order.
---@return nil
function M.send_batch(paths, cb)
  -- WSL: some can lie on a Windows drive, others on the Linux file system
  local bin, rest = {}, {} ---@type integer[], integer[]
  for i, path in ipairs(paths) do
    table.insert(recycle_bin.handles(path) and bin or rest, i)
  end
  local results = {}
  ---@param which integer[]
  ---@param how fun(paths: string[], cb: fun(results: TrashResult[]))
  ---@param done fun()
  local function run_part(which, how, done)
    if #which == 0 then return done() end
    local part = vim.tbl_map(function(i)
      return paths[i]
    end, which)
    how(part, function(said)
      for n, i in ipairs(which) do
        results[i] = said[n]
      end
      done()
    end)
  end
  run_part(bin, recycle_bin.send, function()
    run_part(rest, platform.is_mac() and run_mac_batch or run_linux_batch, function()
      cb(results)
    end)
  end)
end

---Return true when a trash CLI is available on the current platform.
---@return boolean
function M.available()
  if platform.is_windows() or platform.is_wsl() or platform.is_mac() then return true end
  return vim.fn.executable("gio") == 1
    or vim.fn.executable("trash-put") == 1
    or vim.fn.executable("trash") == 1
end

---Return a short description of the platform's trash backend.
---@return string
function M.backend_name()
  if platform.is_wsl() then return "PowerShell Recycle Bin (via WSL)" end
  if platform.is_windows() then return "PowerShell Recycle Bin" end
  if platform.is_mac() then
    return vim.fn.executable("trash") == 1 and "trash CLI" or "AppleScript Finder"
  end
  if vim.fn.executable("gio") == 1 then return "gio" end
  if vim.fn.executable("trash-put") == 1 then return "trash-cli" end
  return "XDG Trash (mv)"
end

return M
