---@module 'filetree.features.fileops.trash.platform'
---@brief Platform-specific "send to trash" implementations.

local platform = require("filetree.util.platform")
local ps_escape = require("lib.nvim.cross.powershell").escape_single

local M = {}

---@class TrashResult : Filetree.Trash.Recycled
---@field ok boolean
---@field err string?
---@field code integer?  The exit code of the program, when it is about this item alone.
---@field said string?  The first line of what a failed program wrote to its error output.
---@field path string?   Where the item lies, when it was not deleted and `trash.guard` moved it.
---@field no_trash "put back"|"unsure"|nil  It is still there for want of a bin: the program would have deleted it for
---                                        good, or nobody can tell and it was not started.

---What is said of an item that was not sent, because it may be deleted for good.
---@return TrashResult
function M.unsure()
  return {
    ok = false,
    err = "it is not certain that there is a trash for it, so it was left alone",
    no_trash = "unsure",
  }
end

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
  argv = require("filetree.util.start_argv")(argv)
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
        cb({
          ok = ok,
          err = not ok and err_msg or nil,
          code = res.code,
          said = not ok and (res.stderr or ""):match("[^\r\n]+") or nil,
        })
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

-- ── Windows ───────────────────────────────────────────────────────────────────

---@internal
---The exit code of `trash_windows`'s script for "this drive may have no bin".
local NO_BIN = 3

---@internal
---PowerShell: `Get-Bin 'C'`, how many bytes an item may have to be sure to go to the Recycle Bin of that drive, 0 when
---there is none. Only a fixed drive has one, unless it is switched off, for the drive ("Don't move files to the Recycle Bin") or by a policy. A key or a
---value that is not there is Windows' own default, the bin is on; whatever cannot be found out or read means no.
---`OpenSubKey` tells the two apart: nothing for a missing key, an exception for one that may not be read.
---No double quote in here: the script is one argument of a command line.
local GET_BIN = table.concat({
  [[function Read-Setting($hive, $path, $name) {]],
  [[$key = $hive.OpenSubKey($path); if ($null -eq $key) { return 0 };]],
  [[$value = $key.GetValue($name); if ($null -eq $value) { return 0 }; return [int64]$value };]],
  [[function Get-Bin($l) { $ErrorActionPreference = 'Stop'; try {]],
  [[$info = New-Object IO.DriveInfo $l; if ($info.DriveType -ne 'Fixed') { return 0 };]],
  [[$user = [Microsoft.Win32.Registry]::CurrentUser; $all = [Microsoft.Win32.Registry]::LocalMachine;]],
  [[$base = 'Software\Microsoft\Windows\CurrentVersion';]],
  [[foreach ($hive in $user, $all) {]],
  [[if ((Read-Setting $hive ($base + '\Policies\Explorer') 'NoRecycleFiles') -ne 0) { return 0 } };]],
  [[$volume = (mountvol.exe ($l + ':\') /L | Out-String).Trim();]],
  [[if ($LASTEXITCODE -ne 0 -or $volume -notmatch '^\\\\\?\\Volume(\{[0-9a-fA-F-]+\})\\$') { return 0 };]],
  [[$path = $base + '\Explorer\BitBucket\Volume\' + $Matches[1];]],
  [[if ((Read-Setting $user $path 'NukeOnDelete') -ne 0) { return 0 };]],
  [[$max = 1MB * (Read-Setting $user $path 'MaxCapacity');]],
  -- not set yet: Windows starts with 5 % of the drive, and more on a small one
  [[if ($max -le 0) { $max = [int64]($info.TotalSize / 20) };]],
  [[return $max } catch { return 0 } }; ]],
}, " ")

---@internal
---PowerShell: `Test-Fits 'C:\dir' $max`, whether the files in a folder are smaller than that together. It stops at the
---limit, and what cannot be read does not fit. A link or a junction to a folder is not followed: only the link goes to
---the bin. Any other folder with a reparse point (OneDrive) holds files of its own and is counted; Windows PowerShell
---tells the two apart since 5.0. What counts is the size of the bin, not what is free in it: Windows makes room by
---throwing out the oldest items.
---One file with a path of 260 characters or more, and Windows deletes the whole folder for good (measured: 259 goes to
---the bin, 261 does not). `$long` is what the path is longer than written, for a short name like `RUNNER~1`.
---No double quote in here either.
local TEST_FITS = table.concat({
  [[function Test-Fits($path, $max, $long) { $ErrorActionPreference = 'Stop'; try {]],
  [[if ($PSVersionTable.PSVersion.Major -lt 5) { return $false };]],
  [[$sum = [int64]0; $todo = New-Object Collections.Stack; $todo.Push((New-Object IO.DirectoryInfo $path));]],
  [[while ($todo.Count -gt 0) { foreach ($e in $todo.Pop().EnumerateFileSystemInfos()) {]],
  [[if ($e.FullName.Length + $long -ge 260) { return $false };]],
  [[if ($e -is [IO.FileInfo]) { $sum += $e.Length; if ($sum -ge $max) { return $false } }]],
  [[elseif (-not ($e.Attributes -band [IO.FileAttributes]::ReparsePoint) -or -not $e.LinkType) { $todo.Push($e) } } };]],
  [[return $sum -lt $max } catch { return $false } }; ]],
}, " ")

---@param path string  Absolute path. For the WSL caller below this is
---                    already the *converted* Windows-style path, so
---                    `isdirectory` on it would test the wrong filesystem --
---                    that caller passes `is_dir` explicitly instead.
---@param cb fun(result: TrashResult)
---@param is_dir boolean?  Defaults to `vim.fn.isdirectory(path) == 1`.
---@param timeout_ms integer?
---@param drive Filetree.Trash.NeedsBin?
local function trash_windows(path, cb, is_dir, timeout_ms, drive)
  -- Paths need native backslash separators for the .NET APIs below, and
  -- PowerShell single-quoted strings escape an embedded quote by doubling it
  -- ('' not \'), and treat U+2018..U+201B as quotes too, so a path containing
  -- one breaks (or escapes) the script otherwise; see lib.nvim.cross.powershell.
  -- Handled the same way in trash/undo.lua's restore_windows.
  local win_path = ps_escape((path:gsub("/", "\\")))
  if is_dir == nil then is_dir = vim.fn.isdirectory(path) == 1 end

  -- Microsoft.VisualBasic.FileIO.FileSystem, NOT Shell.Application's
  -- ParseName(...).InvokeVerb('delete') (what this used to be): that verb
  -- replays the exact same shell action as a manual Explorer delete,
  -- INCLUDING the "Are you sure you want to move this item to the Recycle
  -- Bin?" confirmation dialog -- which this script can never answer
  -- (-NonInteractive, no window for the user to even find). One marked file
  -- landing on that verb silently stalls the whole batch: do_trash's
  -- callback for that path never fires, so run_all's chain never reaches the
  -- paths queued after it, until a human notices the invisible dialog and
  -- clicks it (by which point the rest of the batch has usually been
  -- re-done by hand). UIOption.OnlyErrorDialogs suppresses exactly that
  -- confirmation while still surfacing real errors (permission denied, path
  -- too long, file in use, ...) as a non-zero exit via the try/catch below.
  local method = is_dir and "DeleteDirectory" or "DeleteFile"
  local script = string.format(
    "Add-Type -AssemblyName Microsoft.VisualBasic; "
      .. "try { [Microsoft.VisualBasic.FileIO.FileSystem]::%s("
      .. "'%s', "
      .. "[Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs, "
      .. "[Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin) } "
      .. "catch { exit 1 }",
    method,
    win_path
  )
  local answer = cb
  if drive then
    local fits = (" -or '%s'.Length + %d -ge 260"):format(win_path, drive.long)
    if drive.folder then
      fits = fits .. (" -or -not (Test-Fits '%s' $max %d)"):format(win_path, drive.long)
    end
    script = ("%s$max = Get-Bin '%s'; if ($max -le %d%s) { exit %d }; %s"):format(
      GET_BIN .. (drive.folder and TEST_FITS or ""),
      drive.letter,
      drive.size,
      fits,
      NO_BIN,
      script
    )
    answer = function(result)
      cb(result.code == NO_BIN and M.unsure() or result)
    end
  end
  -- Also the WSL route (trash_wsl below): there only `powershell.exe` is on PATH.
  run(
    { platform.powershell_exe(), "-NoProfile", "-NonInteractive", "-Command", script },
    "PowerShell trash failed",
    answer,
    timeout_ms
  )
end

---@internal
---One PowerShell process for the WHOLE batch instead of one per path.
---
---powershell.exe's own startup plus loading the Microsoft.VisualBasic
---assembly costs several hundred ms to a couple of seconds each (worse
---under real-time antivirus scanning of every new process) -- multiplied by
---a multi-mark batch, that is where "trashing 26 files took 30 seconds"
---comes from. Every individual FileSystem.DeleteFile/DeleteDirectory call
---*inside* one already-running process is comparatively instant, so
---amortizing the startup cost across the batch is the actual win, not
---making each delete itself faster.
---@param targets { win_path: string, is_dir: boolean, drive: Filetree.Trash.NeedsBin? }[]  win_path already
---       backslash/quote-escaped, same as trash_windows above; `drive`: only with a bin.
---@param cb fun(results: TrashResult[])  one result per target, same order.
local function run_windows_batch(targets, cb)
  local items, test_bin, unless_bin, test_fits = {}, "", "", ""
  for _, t in ipairs(targets) do
    if t.drive then
      test_bin = GET_BIN .. "$bins = @{}; "
      unless_bin = "$d = $t.Drive; if ($d) { "
        .. "if (-not $bins.ContainsKey($d)) { $bins[$d] = Get-Bin $d }; "
        .. "if ($bins[$d] -le $t.Size -or $t.Path.Length + $t.Long -ge 260 "
        .. "-or ($t.Folder -and -not (Test-Fits $t.Path $bins[$d] $t.Long))) "
        .. "{ @{Ok=$false;NoBin=$true}; continue } }; "
      if t.drive.folder then test_fits = TEST_FITS end
    end
    items[#items + 1] = string.format(
      "@{Path='%s';IsDir=$%s%s}",
      t.win_path,
      t.is_dir and "true" or "false",
      t.drive
          and (";Drive='%s';Size=%d;Folder=$%s;Long=%d"):format(
            t.drive.letter,
            t.drive.size,
            tostring(t.drive.folder),
            t.drive.long
          )
        or ""
    )
  end

  -- Each target's own try/catch means one failure (locked file, permission
  -- denied) does not abort the rest of the batch -- same "independent
  -- failures" contract run_all already relies on for the per-path chain.
  -- $results is force-cast to [array] so a 1-target batch still comes back
  -- as a JSON array from ConvertTo-Json below, instead of Windows
  -- PowerShell 5.1's usual "a 1-element pipeline collapses to a bare
  -- object" behaviour.
  local script = test_bin
    .. test_fits
    .. "Add-Type -AssemblyName Microsoft.VisualBasic; "
    .. "$targets = @("
    .. table.concat(items, ",")
    .. "); "
    .. "[array]$results = foreach ($t in $targets) { "
    .. "try { "
    .. unless_bin
    .. "if ($t.IsDir) { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($t.Path, "
    .. "[Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs, "
    .. "[Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin) } "
    .. "else { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($t.Path, "
    .. "[Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs, "
    .. "[Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin) } "
    .. "@{Ok=$true} "
    .. "} catch { @{Ok=$false;Err=$_.Exception.Message} } "
    .. "}; "
    .. "ConvertTo-Json -InputObject $results -Compress"

  require("filetree.util.start_text").system(
    require("filetree.util.start_argv")({
      "powershell",
      "-NoProfile",
      "-NonInteractive",
      "-Command",
      script,
    }),
    { text = true },
    function(res)
      vim.schedule(function()
        cb(M._parse_batch_output(res, #targets))
      end)
    end
  )
end

---@internal
---Decode `run_windows_batch`'s JSON stdout into one `TrashResult` per
---target, tolerating a non-zero exit (the whole process failed to even
---start the script) and unparseable output (a PowerShell version quirk)
---by falling back to "every target failed" rather than erroring.
---@param res vim.SystemCompleted
---@param count integer
---@return TrashResult[]
function M._parse_batch_output(res, count)
  local function all_failed(err)
    local results = {}
    for i = 1, count do
      results[i] = { ok = false, err = err }
    end
    return results
  end

  if res.code ~= 0 then return all_failed("PowerShell batch trash failed") end

  local ok_decode, decoded = pcall(vim.json.decode, res.stdout or "")
  if not ok_decode or type(decoded) ~= "table" then
    return all_failed("Could not parse PowerShell batch trash output")
  end

  local results = {}
  for i = 1, count do
    local item = decoded[i]
    if type(item) == "table" and item.Ok == true then
      results[i] = { ok = true }
    elseif type(item) == "table" and item.NoBin == true then
      results[i] = M.unsure()
    else
      results[i] = { ok = false, err = (type(item) == "table" and item.Err) or "unknown error" }
    end
  end
  return results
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
---One process for the whole batch, same idea as `run_windows_batch`: the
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

---The answer for a path that `gio` and `trash-put` must not get: they move a folder with a mount below it like any
---other, and emptying the trash then removes what is mounted. The built-in trash asks the same (`xdg.put`).
---@param path string
---@return TrashResult?
local function refused_for_mount(path)
  local why = require("filetree.features.fileops.trash.xdg").mounted(path)
  if why then return { ok = false, err = "not moved to the trash: " .. why } end
end

---@param path string
---@param cb fun(result: TrashResult)
local function trash_linux(path, cb)
  if vim.fn.executable("gio") == 1 or vim.fn.executable("trash-put") == 1 then
    local refused = refused_for_mount(path)
    if refused then
      return vim.schedule(function()
        cb(refused)
      end)
    end
  end
  -- one item, so what the program says is about this one: "permission denied", "not supported here"
  local function told(result)
    if result.said then result.err = result.err .. ": " .. result.said:gsub("%c", "?") end
    cb(result)
  end
  -- Prefer gio (most widely available on modern desktops)
  if vim.fn.executable("gio") == 1 then
    run({ "gio", "trash", path }, "gio trash failed", told)
    return
  end
  -- trash-cli fallback
  if vim.fn.executable("trash-put") == 1 then
    run({ "trash-put", path }, "trash-put failed", told)
    return
  end
  -- Manual: move to XDG Trash
  M._xdg_batch({ path }, function(results)
    cb(results[1])
  end)
end

---@internal
---The XDG trash without a tool (`xdg.put`): in this process, one rename per item. No `mv`: across file systems it
---copies and then removes, so a failure in the middle left a part here and a part there.
---@param paths string[]
---@param cb fun(results: TrashResult[])  One per path, same order; on the main loop, like the other backends.
function M._xdg_batch(paths, cb)
  local xdg = require("filetree.features.fileops.trash.xdg")
  local results = {}
  for i, path in ipairs(paths) do
    local ran, ok, err = pcall(xdg.put, path)
    if ran and ok then
      results[i] = { ok = true }
    else
      results[i] = { ok = false, err = "not moved to the trash: " .. tostring(ran and err or ok) }
    end
  end
  vim.schedule(function()
    cb(results)
  end)
end

---@internal
---One process for the whole batch: `gio trash` and `trash-put` both accept
---multiple source paths in a single invocation, same as `run_mac_batch`'s
---reasoning -- no generated-script trick needed here either. Per-path outcome
---is determined the same way too: check existence afterward rather than
---trying to attribute one shared exit code across several paths.
---@param paths string[]
---@param cb fun(results: TrashResult[])  one result per input path, same order.
local function run_linux_batch(paths, cb)
  local refused, sent = {}, {}
  local function finish(err_msg)
    local results = {}
    for i, p in ipairs(paths) do
      results[i] = refused[i] or (path_exists(p) and { ok = false, err = err_msg } or { ok = true })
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
    for i, p in ipairs(paths) do
      refused[i] = refused_for_mount(p)
      if not refused[i] then sent[#sent + 1] = p end
    end
    if #sent == 0 then return vim.schedule(finish) end
    vim.list_extend(argv, sent)
    run(argv, err_msg, function(result)
      finish(result.err)
    end)
    return
  end

  -- Manual XDG fallback
  M._xdg_batch(paths, cb)
end

-- ── WSL ───────────────────────────────────────────────────────────────────────

---Whether a path seen from WSL lives on a Windows drive (automounted below /mnt/<letter>). Only
---there the Windows recycle bin applies: a file of the Linux file system reaches Windows as
---a `wsl.localhost` UNC path, a network path, which has no recycle bin, so "send to recycle bin" deletes it
---for good.
---@param path string
---@return boolean
function M.wsl_windows_side(path)
  return path:match("^/mnt/%a/") ~= nil or path:match("^/mnt/%a$") ~= nil
end

---@class Filetree.Trash.NeedsBin
---@field letter string  The drive.
---@field size integer   Of a file, else 0.
---@field folder boolean  A folder, not a link to one: the script adds its files up (`Test-Fits`).
---@field long integer    How many characters its path is longer than written (a short name like `RUNNER~1`).

---@internal
---@param path string
---@param letter string?
---@return Filetree.Trash.NeedsBin?
local function needs_bin(path, letter)
  if not letter then return nil end
  local uv = vim.uv or vim.loop
  local stat, dir = uv.fs_lstat(path), vim.fs.dirname(path)
  return {
    letter = letter,
    -- bytes against characters, so rather too much
    long = math.max(0, #(uv.fs_realpath(dir) or dir) - vim.fn.strchars(dir)),
    size = stat and stat.type == "file" and stat.size or 0,
    folder = stat ~= nil and stat.type == "directory",
  }
end

---@param path string
---@param cb fun(result: TrashResult)
---@param drive Filetree.Trash.NeedsBin?
local function trash_wsl(path, cb, drive)
  -- The Linux file system's own trash for a Linux-side path: the Windows route deleted it for good
  -- (see `wsl_windows_side`) while reporting it as trashed.
  if not M.wsl_windows_side(path) then return trash_linux(path, cb) end

  -- Determined from the ORIGINAL (Linux-side) path, before wslpath below
  -- rewrites it to a Windows-style string that `isdirectory` on this side
  -- can no longer resolve (`trash_windows` would otherwise always fall back
  -- to "file").
  local is_dir = vim.fn.isdirectory(path) == 1

  -- is_wsl() reads the kernel release, so a plain Linux userland on a WSL2 kernel (a container on the
  -- podman machine, a distro without interop) lands here without wslpath; vim.system would throw ENOENT.
  if vim.fn.executable("wslpath") ~= 1 then
    cb({ ok = false, err = "wslpath not found (WSL detected, but no WSL interop)" })
    return
  end

  -- Convert to Windows path and use PowerShell Recycle Bin. Two chained
  -- spawns; both used to block.
  if not vim.system then
    local out = vim.fn.system({ "wslpath", "-w", path }) --[[@as string]]
    local win_path = out:gsub("\n", "")
    if win_path == "" then
      cb({ ok = false, err = "wslpath conversion failed for: " .. path })
      return
    end
    trash_windows(win_path, cb, is_dir, nil, drive)
    return
  end

  vim.system({ "wslpath", "-w", path }, { text = true }, function(res)
    local win_path = (res.stdout or ""):gsub("[\r\n]", "")
    vim.schedule(function()
      -- a wslpath a signal ended has `code` 0 and maybe half a path: that would be another item
      if res.code ~= 0 or (res.signal or 0) ~= 0 or win_path == "" then
        cb({ ok = false, err = "wslpath conversion failed for: " .. path })
        return
      end
      trash_windows(win_path, cb, is_dir, nil, drive)
    end)
  end)
end

-- ── Dispatch ──────────────────────────────────────────────────────────────────

---Send a file or directory to the system trash.
---
---Asynchronous: the result arrives through `cb`, never as a return value.
---@param path string  Absolute path.
---@param cb fun(result: TrashResult)
---@param timeout_ms integer?  Windows only: end the program after this long.
---@param drive string?  Windows and WSL only: a drive letter. The item is left alone unless that drive is sure to have
---                      a Recycle Bin, large enough for a file. Without it the item is sent in any case; see `trash.guard`.
---@return nil
function M.send(path, cb, timeout_ms, drive)
  if platform.is_wsl() then return trash_wsl(path, cb, needs_bin(path, drive)) end
  if platform.is_windows() then
    return trash_windows(path, cb, nil, timeout_ms, needs_bin(path, drive))
  end
  if platform.is_mac() then return trash_mac(path, cb) end
  return trash_linux(path, cb)
end

---Send several paths to trash in as few external processes as possible.
---
---Every backend that can genuinely batch does: native Windows (see
---`run_windows_batch` -- the per-process powershell.exe + COM/.NET startup
---cost was the actual bottleneck for a multi-mark delete, several hundred ms
---to a couple of seconds each), macOS (`run_mac_batch`) and Linux
---(`run_linux_batch`). WSL and pre-0.10 Neovim (no vim.system to parse
---`run_windows_batch`'s JSON stdout with) fall back to a plain sequential
---loop over `M.send`, identical to what callers used to chain by hand --
---neither was ever the reported slowdown, and WSL's own two-hop
---wslpath+PowerShell dance per path is not worth batching on top of.
---@param paths string[]
---@param cb fun(results: TrashResult[])  one result per input path, same order.
---@param drives table<integer, string>?  By the index in `paths`: see `drive` of `M.send`.
---@return nil
function M.send_batch(paths, cb, drives)
  drives = drives or {}
  if #paths == 0 then return cb({}) end

  if vim.system and platform.is_windows() and not platform.is_wsl() then
    local targets = {}
    for i, p in ipairs(paths) do
      targets[i] = {
        win_path = ps_escape((p:gsub("/", "\\"))),
        is_dir = vim.fn.isdirectory(p) == 1,
        drive = needs_bin(p, drives[i]),
      }
    end
    return run_windows_batch(targets, cb)
  end
  if platform.is_mac() then return run_mac_batch(paths, cb) end
  if platform.is_linux() and not platform.is_wsl() then return run_linux_batch(paths, cb) end

  local results = {}
  local i = 0
  local function step()
    i = i + 1
    if i > #paths then return cb(results) end
    M.send(paths[i], function(result)
      results[i] = result
      step()
    end, nil, drives[i])
  end
  step()
end

---Return true when there is a way to the trash on the current platform. On Linux there always is one: without a
---tool it is the XDG trash of this plugin (`_xdg_batch`).
---@return boolean
function M.available()
  if platform.is_windows() or platform.is_wsl() or platform.is_mac() then return true end
  if platform.is_linux() then return true end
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
  return "XDG trash (built in)"
end

return M
