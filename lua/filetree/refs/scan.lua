---@module 'filetree.refs.scan'
--- Candidate discovery for the reference engine.
---
--- Two stages, both cheap:
---
---   1. a fixed-string ripgrep pre-filter (`--files-with-matches`) using the
---      provider's `needles`, restricted to the provider's `extensions`, so a
---      project-wide scan only ever reads a handful of files;
---   2. per candidate file, every line is handed to the provider's `extract`,
---      which does the real (path-resolving) verification.
---
--- Line content comes from a *loaded buffer* when the candidate file has one,
--- and from disk otherwise — the same source the apply step will write back
--- to, so the content-verify in `filetree.refs.apply` can never be defeated by
--- unsaved edits sitting between scan and apply.
---
--- Without ripgrep the pre-filter degrades to a capped libuv walk
--- (`scan.max_files`) rather than turning the whole feature off.

local ftpath = require("filetree.util.path")
local ftfs = require("filetree.util.fs")
local notify = require("filetree.util.notify").create("[filetree.refs]")

-- Optional: a project without ripgrep can hold thousands of files, and the
-- fallback walk below reads every extension-matching one. No-op without
-- lib.nvim.
local progress = require("filetree.util.progress")
local slices = require("filetree.util.slices")

local M = {}

-- Directories never worth scanning for references. Not routed through
-- util.ignore on purpose: util.ignore is the *display* ignore list, which the
-- user may legitimately want to differ from what a reference scan traverses.
-- Exported (not `@internal`) so `filetree.refs.own_links`'s directory-move
-- walk -- the same "walk a tree for reference-bearing files" concern, just
-- the outgoing direction -- prunes the identical set instead of drifting.
-- Pruned at any depth and on every scan path alike: ripgrep, the walk's git
-- listing (even for a tracked folder of that name) and the plain walk, so
-- the two candidate searches never disagree about such a folder.
---@type table<string, boolean>
M.PRUNE_DIRS = {
  [".git"] = true,
  ["node_modules"] = true,
  [".venv"] = true,
  ["venv"] = true,
  ["dist"] = true,
  ["build"] = true,
  ["target"] = true,
  ["vendor"] = true,
  [".next"] = true,
  [".cache"] = true,
  ["__pycache__"] = true,
}
local PRUNE_DIRS = M.PRUNE_DIRS

-- Of those, the ones that hold generated or third-party files. A project may keep files of its own under
-- such a name, so what offers something for deletion names the ones it found (`unread_note`).
---@type table<string, boolean>
M.UNREAD_DIRS = {
  ["build"] = true,
  ["dist"] = true,
  ["target"] = true,
  ["vendor"] = true,
}

-- How long `unread_dirs` looks for them, and how many of them a note names.
local UNREAD_BUDGET_MS = 50
local UNREAD_NAMED = 5

---The folders under `root` that are not read for references, relative to it, shallow ones found
---first. Looks for a short time only: in a very large tree a deep one can be missed.
---@param root string
---@return string[] found
---@return boolean cut  the time ran out before every folder was looked at
function M.unread_dirs(root)
  local uv = vim.uv
  local base = ftpath.slashify(root):gsub("/+$", "")
  local found, queue, head = {}, { "" }, 1
  local deadline = M.clock() + UNREAD_BUDGET_MS * 1e6
  while queue[head] and M.clock() < deadline do
    local rel = queue[head]
    head = head + 1
    local handle = uv.fs_scandir(base .. "/" .. rel)
    while handle do
      local name, kind = uv.fs_scandir_next(handle)
      if not name then break end
      if kind == "directory" then
        local sub = rel == "" and name or (rel .. "/" .. name)
        if M.UNREAD_DIRS[name] then
          found[#found + 1] = sub .. "/"
        elseif not PRUNE_DIRS[name] then
          queue[#queue + 1] = sub
        end
      end
    end
  end
  table.sort(found)
  return found, queue[head] ~= nil
end

---`unread_dirs` as the end of a message; nil when there is none. When not every folder could be looked
---at, the message says which names are left out, found or not.
---@param root string
---@return string?
function M.unread_note(root)
  local found, cut = M.unread_dirs(root)
  if #found == 0 then
    if not cut then return nil end
    return "not searched (generated or third-party): any build/, dist/, target/ and vendor/ folder"
  end
  local more = #found > UNREAD_NAMED and (" and %d more"):format(#found - UNREAD_NAMED) or ""
  return "not searched (generated or third-party): "
    .. table.concat(found, ", ", 1, math.min(#found, UNREAD_NAMED))
    .. more
    .. (cut and " (and any further build/, dist/, target/ or vendor/)" or "")
end

---What to say about a search that ripgrep did not finish.
---@param ms integer  the limit it had
---@return string
function M.timeout_text(ms)
  return ("the reference search did not finish within %d ms (refs.scan.timeout_ms)"):format(ms)
end

-- ── Line access ───────────────────────────────────────────────────────────────

---@internal
---Find a loaded buffer whose name is `file` (separator-normalized compare, so a
---forward-slash buffer name matches an OS-native path on Windows), or names
---it through another folder: Neovim resolves a linked folder in the name of a
---buffer, the search keeps the spelling of its root. Only the folder is
---resolved: a file that is a link itself is not the file it leads to. Called
---for every candidate of a search, so a folder is looked at only when a buffer
---has a file of the same name open.
---@param file string
---@return integer|nil
function M.buffer_for(file)
  local key = ftpath.slashify(file)
  local tail = key:match("/[^/]*$") or key
  local folded = vim.fn.has("win32") == 1 and tail:lower() or nil
  local same_tail = {} ---@type { buf: integer, name: string }[]
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) and vim.api.nvim_buf_is_loaded(b) then
      local name = vim.api.nvim_buf_get_name(b)
      if name ~= "" then
        name = ftpath.slashify(name)
        if name == key then return b end
        local its = name:sub(-#tail)
        if its == tail or (folded and its:lower() == folded) then
          same_tail[#same_tail + 1] = { buf = b, name = name }
        end
      end
    end
  end
  local entry = #same_tail > 0 and ftpath.entry_key(key) or nil
  for _, open in ipairs(same_tail) do
    if ftpath.entry_key(open.name) == entry then return open.buf end
  end
  return nil
end

---Lines of `file`, preferring a loaded buffer over the on-disk content.
---@param file string
---@return string[]|nil
function M.lines_of(file)
  local bufnr = M.buffer_for(file)
  if bufnr then return vim.api.nvim_buf_get_lines(bufnr, 0, -1, false) end
  local ok, lines = pcall(vim.fn.readfile, file)
  if not ok or type(lines) ~= "table" then return nil end
  return lines
end

---@internal
---`lines_of` for looking for references: a UTF-16 file (what PowerShell 5 writes with `>`) is decoded, else
---none of its links would be seen. Not for rewriting: the decoded lines must not be written back.
---@param file string
---@return string[]|nil
function M.search_lines(file)
  local lines = M.lines_of(file)
  local bom = lines and lines[1] and lines[1]:sub(1, 2)
  if bom == "\255\254" or bom == "\254\255" then
    -- required here: `mentions` requires this module
    return require("filetree.refs.mentions").disk_lines(file)
  end
  return lines
end

-- What `fs_stat` answers when there is nothing at a path. Any other error (no permission, a share
-- that does not answer) leaves open what is there.
local NOTHING_THERE = { ENOENT = true, ENOTDIR = true, ELOOP = true }

---@internal
---Whether `file` is gone: nothing at that path, or a symlink whose target is missing. Such a
---file holds no references, so failing to read it says nothing about missing ones.
---@param file string
---@return boolean
function M.is_gone(file)
  local stat, _, code = vim.uv.fs_stat(file)
  return stat == nil and NOTHING_THERE[code] == true
end

-- ── Candidate discovery ───────────────────────────────────────────────────────

---@internal
---The files a finished ripgrep run could not open, read from its stderr, when every line there is
---such a per-file error (`rg: <path>: <message> (os error <n>)`) about a file or a dangling link.
---Files that exist come back to be searched again (and reported as unreadable by `run_plan`);
---dangling links are dropped. nil when stderr holds anything else (an unreadable directory, a bad
---argument): then the run's answer cannot be trusted to be whole.
---@param stderr string
---@return string[]|nil
function M.rg_open_errors(stderr)
  -- a failed run that says nothing about why is no finished search
  if not stderr:find("%S") then return nil end
  local files = {}
  for line in stderr:gmatch("[^\r\n]+") do
    local path = line:match("^rg: (.-): .*%(os error %d+%)%s*$")
    if not path then return nil end
    local abs = ftpath.literal(path)
    local stat, _, code = vim.uv.fs_stat(abs)
    if stat and stat.type ~= "file" then return nil end
    if not stat and not NOTHING_THERE[code] then return nil end
    if stat then files[#files + 1] = abs end
  end
  return files
end

---@internal
---@param exts string[]
---@return table<string, boolean>
local function ext_set(exts)
  local set = {}
  for _, e in ipairs(exts) do
    set[e:lower()] = true
  end
  return set
end

-- Needle bytes above which `candidates_rg` feeds its patterns through stdin.
local STDIN_PATTERN_BYTES = 6000

---@internal
---The ripgrep binary to start (see `filetree.util.platform.rg_binary`).
---A field so the specs can swap it.
---@return string
M.rg_binary = require("filetree.util.platform").rg_binary

---@internal
---The monotonic clock (nanoseconds) the shared submodule deadline is measured with.
---A field so the specs can swap it for a deterministic one.
---@return integer
function M.clock()
  return vim.uv.hrtime()
end

-- ripgrep processes still running, keyed by their `vim.SystemObj`.
--
-- Neovim does not stop a `vim.system` child when it exits (on POSIX; on
-- Windows libuv's job object does, but only for its direct children, see
-- `rg_binary`). A search still running at `:qa` (a test that ends while a
-- second plan of the same rename is in flight, an editor closed mid-scan)
-- would outlive the editor. VimLeavePre kills them all.
---@type table<vim.SystemObj, true>
local live_rg = {}
local leave_hook = false

---@internal
---Kill every ripgrep this module started that has not exited yet.
---@return integer killed  how many were still running
function M.kill_live()
  local n = 0
  for obj in pairs(live_rg) do
    live_rg[obj] = nil
    if pcall(obj.kill, obj, "sigkill") then n = n + 1 end
  end
  return n
end

---@internal
---How many ripgrep searches are running right now (for the specs).
---@return integer
function M.live_count()
  local n = 0
  for _ in pairs(live_rg) do
    n = n + 1
  end
  return n
end

local function ensure_leave_hook()
  if leave_hook then return end
  leave_hook = true
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = vim.api.nvim_create_augroup("filetree.refs.scan.rg", { clear = true }),
    desc = "filetree.refs: stop ripgrep searches still running",
    callback = function()
      M.kill_live()
    end,
  })
end

---Start a ripgrep that VimLeavePre stops; `on_done` runs on the main loop.
---@param cmd string[]
---@param opts table  for `vim.system`
---@param on_done fun(result: vim.SystemCompleted)
---@return boolean started
function M.spawn_rg(cmd, opts, on_done)
  ensure_leave_hook()
  -- Set before the spawn: `on_exit` may run before `vim.system` returns.
  local obj ---@type vim.SystemObj?
  local exited = false
  cmd = require("filetree.util.start_argv")(cmd)
  local ok_spawn, spawned = pcall(vim.system, cmd, opts, function(result)
    -- `on_exit` runs in a fast event; table writes are allowed there. The
    -- `timeout` in `opts` makes vim.system kill a hung search itself.
    exited = true
    if obj then live_rg[obj] = nil end
    vim.schedule(function()
      on_done(result)
    end)
  end)
  if not ok_spawn then return false end
  obj = spawned --[[@as vim.SystemObj]]
  if not exited then live_rg[obj] = true end
  return true
end

---@internal
---ripgrep-based candidate search.
---@param root string
---@param needles string[]
---@param exts string[]
---@param cfg FiletreeRefsConfig
---@param cb fun(files: string[]|nil, blind?: boolean, timed_out?: integer)  nil signals "ripgrep
---  unusable, fall back"; `blind`: something could not be searched (an unreadable folder), so `files` may
---  not be all; `timed_out`: the limit in ms the run did not finish within, `files` is what it had by then
local function candidates_rg(root, needles, exts, cfg, cb)
  if vim.fn.executable("rg") == 0 then return cb(nil) end

  -- argv form (not a shell string) on purpose: rg is exec'd directly, so
  -- there is nothing to quote and no dependency on &shell — the same
  -- reasoning as the scan this replaces in smart_rename.
  local cmd =
    { M.rg_binary(), "--files-with-matches", "--fixed-strings", "--color=never", "--ignore-case" }
  if cfg.scan and cfg.scan.respect_gitignore == false then cmd[#cmd + 1] = "--no-ignore" end
  -- A count decides what may be deleted: hidden files (`.github/README.md`) link to files too, and the
  -- user's own ripgrep configuration must not leave any out. The walk fallback reads hidden files anyway.
  if cfg.scan and cfg.scan.sweep then vim.list_extend(cmd, { "--hidden", "--no-config" }) end
  for _, e in ipairs(exts) do
    cmd[#cmd + 1] = "-g"
    cmd[#cmd + 1] = "*." .. e
  end
  -- `**/dir/`, not `dir/*`: a glob with a slash is anchored at the search
  -- root, so `dir/*` left a nested `pkg/vendor/` searched while the walk
  -- prunes that folder at any depth. And not `**/dir/**`: that still lists
  -- `dir` itself, and one that cannot be listed made the whole search count
  -- as incomplete.
  for dir in pairs(PRUNE_DIRS) do
    cmd[#cmd + 1] = "-g"
    cmd[#cmd + 1] = "!**/" .. dir .. "/"
  end
  -- A sweep over a whole folder (`filetree.refs.usage`) hands over one needle
  -- per file; hundreds of `-e` arguments would blow Windows' command-line
  -- limit. Past `STDIN_PATTERN_BYTES` the patterns travel through stdin
  -- (`-f -`) instead -- ordinary renames never get near it.
  local pattern_bytes = 0
  for _, n in ipairs(needles) do
    pattern_bytes = pattern_bytes + #n + 4
  end
  local stdin
  if pattern_bytes > STDIN_PATTERN_BYTES then
    cmd[#cmd + 1] = "-f"
    cmd[#cmd + 1] = "-"
    stdin = table.concat(needles, "\n") .. "\n"
  else
    for _, n in ipairs(needles) do
      cmd[#cmd + 1] = "-e"
      cmd[#cmd + 1] = n
    end
  end
  cmd[#cmd + 1] = "--"
  cmd[#cmd + 1] = root

  local timeout = (cfg.scan and (cfg.scan.rg_timeout_ms or cfg.scan.timeout_ms)) or 3000
  -- `cwd = root`: rg matches `-g` globs against the path relative to its
  -- process cwd, not to the search root. From any other cwd the unanchored
  -- `!**/build/` also matched a pruned name in an *ancestor* of the root
  -- (a project under `.../build/proj`) and dropped every file.
  local opts = { text = true, timeout = timeout, stdin = stdin, cwd = root }
  local started = M.spawn_rg(cmd, opts, function(result)
    -- Out of time: what it printed so far, marked as incomplete. No walk takes over: listing the tree
    -- is synchronous and would block the editor, on top of the time already spent.
    if result.code == 124 then
      local hits = {}
      for line in (result.stdout or ""):gmatch("[^\r\n]+") do
        hits[#hits + 1] = ftpath.literal(line)
      end
      return cb(hits, true, timeout)
    end
    -- rg: 0 = matches, 1 = no matches, >1 = error
    -- A dead search (a crash, a signal) is never
    -- "nothing matches": a rename would then land without its reference
    -- rewrites and nobody would notice. The walk takes over instead; when
    -- its cap cuts it short, it warns and the result is flagged incomplete.
    --
    -- rg also exits 2 when it merely hit an error on the way (one
    -- unreadable directory, a locked file) and still printed every hit it
    -- found. Those hits are a usable answer -- the walk could not read
    -- the unreadable files either -- so only a run a signal ended or one
    -- without any output counts as dead.
    --
    -- A run whose only errors are files it could not open (a dangling symlink, a locked
    -- file) finished its search too, even without a hit: its answer is whole once those
    -- files are added back as candidates (`rg_open_errors`). Treating it as dead sent every
    -- delete in a tree with one dangling link through the slow walk, which then warned
    -- about the link as an unreadable file.
    local stdout = result.stdout or ""
    local extra = {}
    local blind = false
    -- a run a signal ended has `code` 0
    local killed = result.signal ~= nil and result.signal ~= 0
    if result.code > 1 or killed then
      local open_errors = not killed and M.rg_open_errors(result.stderr or "") or nil
      extra = open_errors or {}
      -- an I/O error that is not about one file, such as a folder that cannot be listed:
      -- what lies below was not searched, whoever searches next
      blind = not killed
        and not open_errors
        and (result.stderr or ""):find("%(os error %d+%)") ~= nil
      if killed or (not stdout:find("%S") and not open_errors) then
        notify.debug(
          "ripgrep scan failed (code "
            .. tostring(result.code)
            .. "), falling back to the walk: "
            .. vim.trim(result.stderr or "")
        )
        return cb(nil, blind)
      end
      notify.debug(
        "ripgrep reported errors (code "
          .. tostring(result.code)
          .. "), using its hits: "
          .. vim.trim(result.stderr or "")
      )
    end
    local files = {}
    for line in stdout:gmatch("[^\r\n]+") do
      files[#files + 1] = ftpath.literal(line)
    end
    for _, file in ipairs(extra) do
      files[#files + 1] = file
    end
    cb(files, blind)
  end)
  if not started then return cb(nil) end
end

-- Candidates read per event-loop tick during the ripgrep-free walk. Each cycle
-- here costs a `readfile`, so a project without ripgrep touching thousands of
-- files does not lock the editor for the whole scan. A candidate set this
-- size or smaller stays on the single-tick path below with its timing
-- unchanged.
local WALK_CHUNK_SIZE = 20

---@internal
---Whether `file` holds any of `needles` in its content. A file that cannot be read (locked, no
---permission) counts as a hit: it may hold one, and `run_plan` then reports it as unreadable, as it
---does for a file ripgrep named. Dropping it here left the count looking final without ripgrep.
---A dangling symlink (git lists it like a file) holds nothing and is no hit.
---@param file string
---@param needles string[]
---@return boolean
local function file_hits(file, needles)
  local lines = M.search_lines(file)
  if not lines then return not M.is_gone(file) end
  for _, line in ipairs(lines) do
    local lower = line:lower()
    for _, n in ipairs(needles) do
      if lower:find(n:lower(), 1, true) then return true end
    end
  end
  return false
end

---State shared by the candidate searches of one scan (one `refs.prefetch`,
---one `refs unused` sweep). Every (path, provider) job of a rename runs its
---own ripgrep, and on a loaded machine they tend to time out together: without
---this, each one would list the whole tree again and warn again.
---@class FiletreeRefScanSession
---@field listings table<string, string[]>  listing key → every file under the root
---@field blind    table<string, boolean>   listing key → a folder under the root could not be listed
---@field warned   boolean                   the walk cap warning was shown already

---A fresh scan session, to hand to every `candidates` / `run_plan` call of one scan.
---@return FiletreeRefScanSession
function M.new_session()
  return { listings = {}, blind = {}, warned = false }
end

---What a listing leaves out, and where it notes the folders it could not open.
---@class FiletreeRefTreeWalk
---@field prune table<string, boolean>
---@field problems string[]

---@internal
---Whether any segment of the slash-separated `rel` is a pruned directory.
---@param rel string
---@param prune table<string, boolean>
---@return boolean
local function pruned(rel, prune)
  for seg in rel:gmatch("[^/]+") do
    if prune[seg] then return true end
  end
  return false
end

---@internal
---Nesting limit for submodules inside submodules, against a gitlink loop.
local MAX_SUBMODULE_DEPTH = 8

---@internal
---Every file under `dir` minus the pruned build and dependency folders: what
---the walk looks at when git cannot list `dir`.
---@param dir string
---@param walk? FiletreeRefTreeWalk
---@return string[] files
---@return boolean blind  a folder could not be listed
local function plain_listing(dir, walk)
  local prune = walk and walk.prune or PRUNE_DIRS
  local files, errors = ftfs.collect_recursive(dir, "files", function(name)
    return prune[name] == true
  end)
  if walk then
    for _, err in ipairs(errors or {}) do
      walk.problems[#walk.problems + 1] = err:match("^(.+): [^:]*$") or err
    end
  end
  return files, errors ~= nil
end

local git_listing

---@internal
---The files of the nested repository at `abs` (a checked-out submodule or an
---embedded clone), listed by git within what is left of the time budget. When
---that listing fails or the budget is used up, the plain walk of `abs` stands
---in, so the repository's files are never silently dropped.
---@param abs string
---@param deadline integer  `vim.uv.hrtime()` deadline in nanoseconds
---@param depth integer  nesting level of the nested repository
---@param walk? FiletreeRefTreeWalk
---@return string[] files
---@return boolean blind
local function nested_listing(abs, deadline, depth, walk)
  local remaining = math.floor((deadline - M.clock()) / 1e6)
  if remaining > 0 then
    local files, blind = git_listing(abs, remaining, depth, deadline, walk)
    if files then return files, blind == true end
  end
  return plain_listing(abs, walk)
end

---@internal
---The files under `root` that git does not ignore (tracked plus untracked,
---minus `.gitignore` / `info/exclude` / the global excludes), so the walk
---honours `scan.respect_gitignore` like ripgrep does. nil when git is missing,
---`root` is not inside a work tree, or git fails.
---
---`git ls-files` lists a submodule only as its gitlink (and
---`--recurse-submodules` cannot be combined with `--others`), and an
---untracked embedded repository only as `dir/`, so each checked-out one is
---listed again from inside, with its own ignore rules. ripgrep searches those
---files too. All nested listings share the one `timeout` budget.
---@param root string
---@param timeout integer  milliseconds
---@param depth? integer  nesting level, 0 for the root
---@param deadline? integer  shared `vim.uv.hrtime()` deadline (nanoseconds)
---@param walk? FiletreeRefTreeWalk
---@return string[]|nil files
---@return boolean? blind  git or the plain walk of a nested repository could not open a folder
function git_listing(root, timeout, depth, deadline, walk)
  local prune = walk and walk.prune or PRUNE_DIRS
  depth = depth or 0
  deadline = deadline or (M.clock() + timeout * 1e6)
  if vim.fn.isdirectory(root) ~= 1 or vim.fn.executable("git") == 0 then return nil end
  -- through lib.nvim: the repository's own configuration then starts no program (`core.fsmonitor`)
  local ok, res = pcall(function()
    return require("lib.nvim.git").run({
      "ls-files",
      "-z",
      "--stage",
      "--cached",
      "--others",
      "--exclude-standard",
      -- git's warnings are read below, and they come translated
    }, { dir = root, timeout_ms = timeout, env = { LC_ALL = "C" } })
  end)
  -- not `ok` as well for a git a signal ended, which listed a part of the files
  if not ok or not res.ok then return nil end
  local base = ftpath.slashify(root):gsub("/+$", "")
  local out, seen = {}, {}
  -- git names a folder it may not list and goes on, with exit code 0; one that is left out anyway
  -- hides nothing
  local blind = false
  for dir in (res.stderr or ""):gmatch("could not open directory '(.-)'") do
    if not pruned(dir, prune) then
      blind = true
      if walk then walk.problems[#walk.problems + 1] = base .. "/" .. dir:gsub("/+$", "") end
    end
  end
  for entry in (res.stdout or ""):gmatch("[^%z]+") do
    -- `--stage` prefixes tracked entries with "<mode> <object> <stage><TAB>";
    -- untracked ones (`--others`) come bare.
    local mode, rel = entry:match("^(%d+) %x+ %d\t(.*)$")
    rel = rel or entry
    if not seen[rel] and not pruned(rel, prune) then
      seen[rel] = true
      local abs = (base .. "/" .. rel):gsub("/+$", "")
      -- A gitlink, or an untracked directory git lists as `dir/` because it
      -- holds a repository of its own. Not checked out (no `.git` inside):
      -- nothing to search, and `git -C` there would answer for the
      -- superproject.
      local nested = mode == "160000" or (mode == nil and rel:sub(-1) == "/")
      if nested then
        if depth < MAX_SUBMODULE_DEPTH and vim.uv.fs_stat(abs .. "/.git") then
          local files, nested_blind = nested_listing(abs, deadline, depth + 1, walk)
          blind = blind or nested_blind
          for _, file in ipairs(files) do
            out[#out + 1] = file
          end
        end
      else
        out[#out + 1] = abs
      end
    end
  end
  return out, blind
end

---@internal
---`git_listing` for the specs (the deadline sharing is checked against a fake `M.clock`).
M.git_listing = git_listing

---@internal
---Every file under `root`, as git lists it (`respect`, inside a work tree) or by a plain walk.
---@param root string
---@param timeout integer
---@param respect boolean
---@param walk FiletreeRefTreeWalk
---@return string[] files
function M.list_tree(root, timeout, respect, walk)
  if respect then
    local files = git_listing(root, timeout, 0, nil, walk)
    if files then return files end
  end
  return (plain_listing(root, walk))
end

---@internal
---Every file under `root` the walk may look at, listed once per session.
---@param root string
---@param cfg FiletreeRefsConfig
---@param session FiletreeRefScanSession
---@return string[] files
---@return boolean blind  a folder could not be listed
local function list_files(root, cfg, session)
  local respect = not (cfg.scan and cfg.scan.respect_gitignore == false)
  local key = (respect and "git:" or "all:") .. root
  local cached = session.listings[key]
  if cached then return cached, session.blind[key] == true end
  local all, blind
  if respect then
    all, blind = git_listing(root, (cfg.scan and cfg.scan.timeout_ms) or 3000)
  end
  if not all then
    all, blind = plain_listing(root)
  end
  session.listings[key], session.blind[key] = all, blind == true
  return all, blind == true
end

---@internal
---ripgrep-free fallback: walk the tree, keep files with a matching extension,
---and plain-find the needles in their content. Capped by `scan.max_files`.
---With `scan.respect_gitignore` (the default) and `root` inside a git work
---tree, the listing comes from git, so gitignored files stay out exactly as
---they do for ripgrep.
---
---Over `WALK_CHUNK_SIZE` candidates the reads are spread `WALK_CHUNK_SIZE` per
---event-loop tick with a `[filetree.refs]` progress indicator, mirroring
---`filetree.refs.apply`'s chunked path.
---@param root string
---@param needles string[]
---@param exts string[]
---@param cfg FiletreeRefsConfig
---@param cb fun(files: string[], incomplete?: boolean)  `incomplete`: the cap cut the walk short, it was cancelled, or a folder could not be listed
---@param rg_failed boolean  ripgrep exists but its run died (timeout, crash); only changes the cap warning
---@param session FiletreeRefScanSession
local function candidates_walk(root, needles, exts, cfg, cb, rg_failed, session)
  local max_files = (cfg.scan and cfg.scan.max_files) or 5000
  local wanted = ext_set(exts)

  local all, blind = list_files(root, cfg, session)

  ---@type string[]
  local candidates = {}
  for _, file in ipairs(all) do
    local ext = file:match("%.([%w_]+)$")
    if ext and wanted[ext:lower()] then candidates[#candidates + 1] = file end
  end

  local capped = #candidates > max_files
  local total = capped and max_files or #candidates
  -- One warning per scan, however many of its jobs hit the cap.
  if capped and not session.warned then
    session.warned = true
    notify.warn(
      rg_failed
          and string.format(
            "ripgrep reference scan failed; the fallback walk stopped at %d files, references may be missing (raise refs.scan.max_files)",
            max_files
          )
        or string.format(
          "reference scan stopped at %d files (install ripgrep for the fast path, or raise refs.scan.max_files)",
          max_files
        )
    )
  end

  local out = {}

  if total <= WALK_CHUNK_SIZE then
    for i = 1, total do
      if file_hits(candidates[i], needles) then out[#out + 1] = candidates[i] end
    end
    return vim.schedule(function()
      cb(out, capped or blind)
    end)
  end

  local h = progress.create({ title = "[filetree.refs]" })
  local i = 0

  local function step()
    if h and h.cancelled then
      -- Candidates found so far are still reported -- a partial reference
      -- scan is more useful than none. Flagged incomplete so a counting
      -- caller (`filetree.refs.usage`) does not mistake it for a full answer.
      return cb(out, true)
    end

    local last = math.min(i + WALK_CHUNK_SIZE, total)
    for j = i + 1, last do
      if file_hits(candidates[j], needles) then out[#out + 1] = candidates[j] end
    end
    i = last

    if h then h:update({ text = "scanning references…", current = i, total = total }) end

    if i < total then
      -- from a timer: what `vim.schedule` queues runs before the editor looks at the keyboard again
      vim.defer_fn(step, 0)
      return
    end

    if h then h:finish(string.format("%d candidate(s) found", #out)) end
    cb(out, capped or blind)
  end

  step()
end

---Files that may contain a reference matching `needles`.
---@param root string
---@param needles string[]
---@param exts string[]
---@param cfg FiletreeRefsConfig
---@param cb fun(files: string[], incomplete?: boolean, timed_out?: integer)  `incomplete`: files may be missing: the walk fallback (which takes over when ripgrep is missing or its run died) was capped or cancelled, either search met a folder it could not list, or ripgrep ran out of time; `timed_out`: that limit in ms
---@param session? FiletreeRefScanSession  shared by the calls of one scan (see `new_session`); a fresh one when omitted
function M.candidates(root, needles, exts, cfg, cb, session)
  if #needles == 0 or #exts == 0 then return cb({}) end
  session = session or M.new_session()

  -- Both backends funnel through here, and they did NOT agree on how to spell
  -- a path. ripgrep is handed a root with forward slashes and prints its hits
  -- as `<root>\rel\path.lua`, so on Windows every candidate came back with
  -- mixed separators; the libuv walk returns clean forward slashes. Same file,
  -- two spellings, decided by whether the user happens to have ripgrep
  -- installed -- and `ref.file` is what `apply` groups by, what the undo stack
  -- keys on, and what the chooser shows.
  --
  -- Nothing was visibly broken (`buffer_for` compares slashified, and one scan
  -- never mixes the two backends), but "the same file has two names depending
  -- on the machine" is the kind of thing that stays harmless only until
  -- something dedups on it. `slashify` is this repo's canonical separator, so
  -- candidates get it once, here, rather than at each of the places that
  -- would otherwise have to remember.
  local function normalized(files, next_cb, incomplete, timed_out)
    for i = 1, #files do
      files[i] = ftpath.slashify(files[i])
    end
    return next_cb(files, incomplete, timed_out)
  end

  candidates_rg(root, needles, exts, cfg, function(files, blind, timed_out)
    if files then return normalized(files, cb, blind or nil, timed_out) end
    candidates_walk(root, needles, exts, cfg, function(walked, incomplete)
      return normalized(walked, cb, incomplete or blind or nil)
    end, vim.fn.executable("rg") == 1, session)
  end)
end

-- ── Plan execution ────────────────────────────────────────────────────────────

---What a search reads is taken in pieces of the files and of this many lines of one (see
---`filetree.util.slices`; several searches answered in one go share a piece's time).
local LINES_PER_UNIT = 50

---Run one provider plan for one moved path and deliver the refs it found.
---@param plan FiletreeRefPlan
---@param ctx FiletreeRefCtx
---@param cb fun(refs: FiletreeRef[], incomplete?: boolean, unreadable?: string[], timed_out?: integer)  `incomplete`: the candidate search was cut short, refs may be missing; `unreadable`: candidates that could not be read (locked, no permission), whose refs are missing; `timed_out`: see `candidates`
---@param session? FiletreeRefScanSession  shared by every job of one scan (see `new_session`)
function M.run_plan(plan, ctx, cb, session)
  M.candidates(
    ctx.root,
    plan.needles,
    plan.extensions,
    ctx.cfg,
    function(files, incomplete, timed_out)
      local refs, unreadable = {}, {}
      -- many candidates (a file that a thousand others link to) are read in pieces
      slices.run(1, function(tick)
        for _, file in ipairs(files) do
          tick()
          local lines = M.lines_of(file)
          -- A candidate the search named but nobody can read may hold references: the count is then
          -- only a lower bound, and the caller must be able to say so. A dangling symlink, or a file
          -- deleted since the search, holds none: not unreadable.
          if not lines and not M.is_gone(file) then unreadable[#unreadable + 1] = file end
          if lines then
            for i, text in ipairs(lines) do
              -- one file that links to a thousand others is work of its own
              if i % LINES_PER_UNIT == 0 then tick() end
              local found = plan.extract(file, i, text)
              for _, r in ipairs(found or {}) do
                refs[#refs + 1] = r
              end
            end
          end
        end
        tick() -- what is done with the answer starts on a fresh piece
        cb(refs, incomplete, unreadable, timed_out)
      end, { shared = true, drain = false })
    end,
    session
  )
end

return M
