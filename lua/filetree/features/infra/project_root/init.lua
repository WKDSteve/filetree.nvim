---@module 'filetree.features.infra.project_root'
---@brief Project root detection from a file path.
---@description
--- Walks up the directory tree from a given path looking for root markers.
--- Returns the deepest directory that contains a recognized marker file,
--- or the original directory when no marker is found.
---
--- A network path answers slowly: every marker of every folder above is a question,
--- and a glob marker needs the folder's listing, which takes tens of seconds for a
--- large one. Both are asked off the main loop, in threads that Neovim does not wait
--- for when it ends (the listing through `util.dir_reader`).
---
--- What a caller of `M.find` gets, always at once or after `M.LISTING_BUDGET_MS`:
--- - every folder has answered: the root and `true`. Only this is cached.
--- - a folder has not answered: a stand-in and `false`. The folder counts as "no
---   marker", so the stand-in is a root further up, or the fallback. It is never
---   cached. Asking again neither waits nor asks the same folder again; it gives
---   the stand-in until the answer is there, and the real root from then on.
---
--- `M.settle` calls back once the real root is known.
---
--- Integrates with cwd_sync: when enabled, open_reveal uses the project root
--- as the tree root instead of the buffer's immediate parent directory.

local M = {}

local uv = vim.uv or vim.loop
local dir_reader = require("filetree.util.dir_reader")

---@type FiletreeProjectRootConfig
local DEFAULTS = {
  enabled = false,
  markers = {
    ".git",
    ".hg",
    ".svn",
    "package.json",
    "package-lock.json",
    "yarn.lock",
    "pnpm-lock.yaml",
    "Cargo.toml",
    "go.mod",
    "pyproject.toml",
    "setup.py",
    "setup.cfg",
    "Makefile",
    "CMakeLists.txt",
    "*.rockspec",
    ".luarc.json",
    "selene.toml",
    "mix.exs",
    "build.zig",
  },
  fallback = "parent",
  cache = true,
  -- How many directories the cache holds before it is cleared in one shot.
  max_cache_entries = 1000,
}

---@type FiletreeProjectRootConfig
local _cfg = vim.deepcopy(DEFAULTS)

---Option schema (see `filetree.config.schema`): exactly what
---`features.project_root` accepts. Keep it in step with the keys this module reads;
---`TESTS/config_schema.lua` fails when it drifts.
---@type FiletreeSchema
M.SCHEMA = {
  markers = { "table", of = "string" },
  fallback = { "string", enum = { "cwd", "parent" } },
  cache = "boolean",
  max_cache_entries = { "number", min = 1 },
}

-- ── Cache ─────────────────────────────────────────────────────────────────────
-- A directory's project root essentially never changes within a session, so
-- every directory visited on a walk is cached, not just the query directory
-- itself -- e.g. resolving "/a/b/c/d" (root "/a") also caches "/a/b/c" and
-- "/a/b" as root "/a", so a later query for either hits the cache directly
-- instead of re-walking. Keyed by directory (not by file), since every file
-- in the same directory shares the same root -- this is deliberately a plain
-- hash map (O(1) lookup by path), not a ring buffer: a ring buffer bounds an
-- ordered *history*, but what's needed here is key-based lookup, which a
-- table already gives for free. A walk also stops at the first directory that
-- is already cached and adopts its answer, so it never re-walks a known chain.
-- Capped and cleared in one shot (not a real
-- LRU) once it grows past `features.project_root.max_cache_entries`, so a
-- very long session visiting
-- many one-off directories can't grow this unboundedly.
---@type table<string, string|false>  dir -> root, or false for "no root found"
local _cache = {}
---Listings that have been asked for and not read yet, so that a slow folder is asked once.
---@type table<string, FiletreeProjectRootListing>
local _listings = {}
---Folder -> the newest question about its plain markers (`<glob marker>\0<folder>`: about the plain name that
---marker ends in). Kept like `_listings`: what has been answered is not asked again until a walk has seen every
---folder.
---@type table<string, FiletreeProjectRootProbe>
local _probes = {}
---@return integer
local function max_cache_entries()
  local ok, ft = pcall(require, "filetree.config")
  if not ok or not ft.get then return 1000 end
  local cfg = (ft.get().features or {}).project_root or {}
  local n = cfg.max_cache_entries
  return (type(n) == "number" and n > 0) and n or 1000
end

---Clear the project-root cache. Call this if a `.git` (or other marker) gets
---added/removed under a directory already visited this session.
function M.clear_cache()
  _cache = {}
  _listings = {}
  _probes = {}
end

-- ── Listings ──────────────────────────────────────────────────────────────────

---How long one walk waits for answers (plain markers and listings), all of them together.
M.LISTING_BUDGET_MS = 200

---How many questions about plain markers may be on their way at once. A folder that never answers keeps
---its thread.
M.MAX_PROBES = 16

---How long `M.settle` waits for slow folders before it gives up (a network drive that is gone).
M.SETTLE_LIMIT_MS = 30000

---@class FiletreeProjectRootListing
---@field done? boolean
---@field names? string[]     The entries (none: the folder could not be read), kept until a walk has seen every
---                           folder it asked about.
---@field waiters? fun()[]    Called on the main loop once the folder has answered (`M.settle`).

---@class FiletreeProjectRootWalk
---@field left integer                   Nanoseconds this walk may still wait.
---@field listed table<string, string[]> Listings this walk has read.
---@field probed table<string, true>     Keys of `_probes` this walk has read.
---@field probe? FiletreeProjectRootProbe  The question this walk has asked itself.
---@field incomplete? boolean            A folder did not answer in time.
---@field no_wait? boolean               Ask, but never hold up the editor for the answer.
---@field pending? FiletreeProjectRootListing|FiletreeProjectRootProbe  One of the questions without an answer.

---@param no_wait? boolean
---@return FiletreeProjectRootWalk
local function new_walk(no_wait)
  return { left = M.LISTING_BUDGET_MS * 1e6, listed = {}, probed = {}, no_wait = no_wait }
end

---A walk has seen every folder: what was kept for it is dropped.
---@param walk FiletreeProjectRootWalk
local function forget(walk)
  for dir in pairs(walk.listed) do
    _listings[dir] = nil
  end
  for key in pairs(walk.probed) do
    _probes[key] = nil
  end
end

---@internal
---The entries of `dir`, or nil when it has not answered within the walk's budget.
---@param dir string
---@param walk FiletreeProjectRootWalk
---@return string[]?
local function list(dir, walk)
  if walk.listed[dir] then return walk.listed[dir] end

  local request = _listings[dir]
  if not request then
    -- A listing that is never read would only occupy one of the few threads that read folders.
    -- A walk that does not wait always asks for one: `settle` repeats it until nothing is missing, and
    -- without a new question that would go round in circles.
    if walk.left <= 0 and (walk.pending or not walk.no_wait) then
      walk.incomplete = true
      return nil
    end
    request = {}
    _listings[dir] = request
    local taken = dir_reader.scandir(dir, function(_, entries)
      request.names = vim.tbl_map(function(entry)
        return entry.name
      end, entries or {})
      request.done = true
      for _, waiter in ipairs(request.waiters or {}) do
        vim.schedule(waiter)
      end
      request.waiters = nil
    end)
    -- A request that is refused never calls back.
    if not taken then request.done = true end
    local started = uv.hrtime()
    -- `fast_only`: nothing that was scheduled runs in the middle of the caller.
    if not walk.no_wait then
      vim.wait(math.ceil(walk.left / 1e6), function()
        return request.done == true
      end, 1, true)
    end
    -- Unanswered, the walk stops waiting: the budget is spent, or Ctrl-C ended the wait, which
    -- vim.wait() swallows.
    walk.left = request.done and walk.left - (uv.hrtime() - started) or 0
  end

  if not request.done then
    walk.incomplete = true
    walk.pending = walk.pending or request
    return nil
  end
  request.names = request.names or {}
  walk.listed[dir] = request.names
  return request.names
end

-- ── Plain markers ─────────────────────────────────────────────────────────────

---@class FiletreeProjectRootProbe
---@field index table<string, integer>  Folder -> its number.
---@field count integer
---@field said table<integer, integer>  An answer for each number: 0 none yet, 1 no marker, 2 a marker. Memory shared
---                                     with the thread (`uint8_t[?]`), or a plain table without one.
---@field thread? uv.luv_thread_t

---What a thread asks the system: which of `dirs`, nearest first, holds one of `names`. The first one that does
---ends it, nobody asks about the folders above. Handed over as bytecode, so nothing from outside is visible here.
---@internal
---@param dirs string    Separated by `\0`.
---@param names string   Separated by `\0`.
---@param exists boolean  Any entry counts. Otherwise a folder or a readable file, as for
---                      `isdirectory()` and `filereadable()`.
---@param said table<integer, integer>
function M._probe(dirs, names, exists, said)
  local fs = vim.uv or vim.loop
  local number = 0
  for dir in dirs:gmatch("[^%z]+") do
    number = number + 1
    local answer = 1
    for name in names:gmatch("[^%z]+") do
      local path = dir .. "/" .. name
      local stat = fs.fs_stat(path)
      if stat and (exists or stat.type == "directory" or fs.fs_access(path, "R")) then
        answer = 2
        break
      end
    end
    said[number] = answer
    if answer == 2 then return end
  end
end

---Every question whose thread is not known to be over. Held by the registry and not by this module: the memory
---has to be there for as long as the thread may write, also after a reload.
---@type FiletreeProjectRootProbe[]
local running = debug.getregistry()["filetree.project_root"] or {}
debug.getregistry()["filetree.project_root"] = running

---Whether everything `probe` will ever say has been said.
---@param probe FiletreeProjectRootProbe
---@return boolean
local function probe_done(probe)
  for number = 1, probe.count do
    if probe.said[number] == 2 then return true end
    if probe.said[number] == 0 then return false end
  end
  return true
end

---@internal
---@param dirs string[]
---@param names string[]
---@param exists boolean
---@return FiletreeProjectRootProbe?  nil: too many questions are without an answer.
local function start_probe(dirs, names, exists)
  for i = #running, 1, -1 do
    if probe_done(running[i]) then
      running[i].thread:join() -- it has nothing left to do
      table.remove(running, i)
    end
  end
  if #running >= M.MAX_PROBES then return nil end

  ---@type FiletreeProjectRootProbe
  local probe = { index = {}, count = #dirs, said = {} }
  for number, dir in ipairs(dirs) do
    probe.index[dir] = number
  end
  local asked, named = table.concat(dirs, "\0"), table.concat(names, "\0")
  local has_ffi, ffi = pcall(require, "ffi")
  if has_ffi then
    probe.said = ffi.new("uint8_t[?]", #dirs + 1) -- zeroed; [0] stays unused
    -- a number holds it: no system gives a process addresses beyond 2^53
    local address = tonumber(ffi.cast("uintptr_t", probe.said))
    local ok, thread = pcall(uv.new_thread, function(code, d, n, e, at)
      loadstring(code)(d, n, e, require("ffi").cast("uint8_t *", at))
    end, string.dump(M._probe), asked, named, exists, address)
    if ok and thread then
      probe.thread = thread
      running[#running + 1] = probe
      return probe
    end
  end
  -- No thread to be had: ask all the same, here.
  for number = 1, #dirs do
    probe.said[number] = 0
  end
  M._probe(asked, named, exists, probe.said)
  return probe
end

---@internal
---The answer for `dir`: whether it holds one of `names`; nil when it has not answered within the walk's budget.
---@param dir string
---@param walk FiletreeProjectRootWalk
---@param dirs string[]    What is asked when nobody has asked yet, `dir` among them.
---@param names string[]
---@param glob? string     The marker, when `names` is the plain end of a glob one.
---@return boolean?
local function probed(dir, walk, dirs, names, glob)
  local prefix = glob and glob .. "\0" or ""
  local key = prefix .. dir
  local probe = _probes[key]
  if not probe then
    probe = start_probe(dirs, names, glob ~= nil)
    if not probe then
      walk.incomplete = true
      walk.pending = walk.pending or running[#running]
      return nil
    end
    walk.probe = probe
    for _, each in ipairs(dirs) do
      _probes[prefix .. each] = probe
    end
  end
  walk.probed[key] = true

  local number = probe.index[dir]
  -- Only the walk that has asked waits, as for a listing.
  if probe.said[number] == 0 and probe == walk.probe and walk.left > 0 and not walk.no_wait then
    local started = uv.hrtime()
    vim.wait(math.ceil(walk.left / 1e6), function()
      return probe.said[number] ~= 0
    end, 1, true)
    walk.left = probe.said[number] ~= 0 and walk.left - (uv.hrtime() - started) or 0
  end
  if probe.said[number] == 0 then
    walk.incomplete = true
    walk.pending = walk.pending or probe
    return nil
  end
  return probe.said[number] == 2
end

-- ── Detection ─────────────────────────────────────────────────────────────────

---@type table<string, vim.regex|false>  one part of a marker -> its compiled form
local _compiled = {}

---@internal
---Whether `name` matches `part`, one part of a glob marker. As with glob(), a leading dot has to
---be written out, and case counts unless 'fileignorecase' is set.
---@param name string
---@param part string
---@return boolean
local function matches(name, part)
  if name:sub(1, 1) == "." and part:sub(1, 1) ~= "." then return false end
  local key = (vim.o.fileignorecase and "\\c" or "\\C") .. part
  if _compiled[key] == nil then
    local ok, re = pcall(function()
      return vim.regex(key:sub(1, 2) .. vim.fn.glob2regpat(part))
    end)
    _compiled[key] = ok and re or false
  end
  local re = _compiled[key]
  return re and re:match_str(name) ~= nil or false
end

---@internal
---The literal ending every name that matches `part` must have, "" when there is none to rely on.
---It spares the regex for almost every entry of a large folder.
---@param part string
---@return string
local function literal_tail(part)
  if part:find("\\", 1, true) then return "" end
  local tail = part:match("[^*?%[%]{}]*$") or ""
  -- 'fileignorecase' folds more than string.lower() does, so only ASCII is compared here.
  if vim.o.fileignorecase and tail:find("[\128-\255]") then return "" end
  return tail
end

---@internal
---Whether `dir` holds an entry that `marker`, a glob, names. The folder is listed rather than handed to
---glob(), which would read its name as a pattern too.
---@param dir string
---@param marker string
---@param walk FiletreeProjectRootWalk
---@return boolean
local function has_match(dir, marker, walk)
  local parts = vim.split(marker, "[/\\]+", { trimempty = true })
  local fold = vim.o.fileignorecase
  local found = { dir } -- what matches the parts so far
  for i, part in ipairs(parts) do
    local here = {}
    if part:find("[*?%[{]") then
      local tail = literal_tail(part)
      if fold then tail = tail:lower() end
      for _, folder in ipairs(found) do
        for _, name in ipairs(list(folder, walk) or {}) do
          local ending = tail == "" or (fold and name:lower() or name):sub(-#tail) == tail
          if ending and matches(name, part) then
            if i == #parts then return true end
            here[#here + 1] = folder .. "/" .. name
          end
        end
      end
    elseif i == #parts then
      for _, folder in ipairs(found) do
        if probed(folder, walk, found, { part }, marker) then return true end
      end
    else
      -- a folder that is not there has no entries
      for _, folder in ipairs(found) do
        here[#here + 1] = folder .. "/" .. part
      end
    end
    found = here
  end
  return false
end

---Answers of the `M.settle` whose callback is running, folder -> root (false: none). With them the
---callback finds what it waited for even when `cache` is off.
---@type table<string, string|false>?
local _settled = nil

---@internal
---Whether `chain[at]` itself holds one of the markers.
---@param chain string[]  The folders of the walk, nearest first.
---@param at integer
---@param walk FiletreeProjectRootWalk
---@return boolean
local function marker_in(chain, at, walk)
  local plain, globs = {}, {}
  for _, marker in ipairs(_cfg.markers) do
    -- Support simple glob patterns like "*.rockspec". Only `marker` is a pattern, the folder is
    -- the name of a real one and is taken literally.
    table.insert(marker:find("*", 1, true) and globs or plain, marker)
  end
  -- The plain ones first: they spare the listing. All folders above go into the same question.
  if #plain > 0 and probed(chain[at], walk, vim.list_slice(chain, at), plain) then return true end
  for _, marker in ipairs(globs) do
    if has_match(chain[at], marker, walk) then return true end
  end
  return false
end

---@param dir string   Absolute directory path to search from.
---@param no_wait? boolean  Ask for the listings, but do not wait for them.
---@return string?  root      Found root, or nil.
---@return boolean  complete  False when a folder on the way has not answered: the root is a guess.
---@return (FiletreeProjectRootListing|FiletreeProjectRootProbe)? pending  A question the complete answer waits for.
local function find_from(dir, no_wait)
  local settled = _settled and _settled[dir]
  if settled ~= nil then return settled or nil, true end
  if _cfg.cache ~= false then
    local cached = _cache[dir]
    if cached ~= nil then return cached or nil, true end
  end

  -- A directory on this walk may already be cached by an earlier walk (a sibling's, say). Its answer
  -- is exactly what continuing from there would produce, so the walk ends there and adopts it.
  local chain, known = { dir }, nil ---@type string[], string|false|nil
  while true do
    local above = vim.fn.fnamemodify(chain[#chain], ":h")
    if above == chain[#chain] then break end
    if _cfg.cache ~= false then known = _cache[above] end
    if known ~= nil then break end
    chain[#chain + 1] = above
  end

  local walk = new_walk(no_wait)
  local found = nil
  local visited = {}
  for at, current in ipairs(chain) do
    visited[at] = current
    if marker_in(chain, at, walk) then
      found = current
      break
    end
  end
  if not found then found = known or nil end

  -- An answer given without having seen every folder is asked for again. What was listed for it
  -- is kept meanwhile: listing it again can take the next walk's whole budget, so that two slow
  -- folders would take turns at it for good.
  if not walk.incomplete then
    forget(walk)
    if _cfg.cache ~= false then
      if vim.tbl_count(_cache) >= max_cache_entries() then _cache = {} end
      for _, d in ipairs(visited) do
        _cache[d] = found or false
      end
    end
  end

  return found, not walk.incomplete, walk.pending
end

---@internal
---Whether `dir` itself holds a marker.
---@param dir string
---@param no_wait? boolean
---@return boolean marked
---@return boolean complete  False when a folder has not answered: `marked` says nothing then.
---@return (FiletreeProjectRootListing|FiletreeProjectRootProbe)? pending
local function marked_here(dir, no_wait)
  ---@type FiletreeProjectRootWalk
  local walk = new_walk(no_wait)
  local marked = marker_in({ dir }, 1, walk)
  if marked or not walk.incomplete then
    forget(walk)
    return marked, true
  end
  return false, false, walk.pending
end

---@param path string
---@return string
local function dir_of(path)
  return vim.fn.isdirectory(path) == 1 and path or vim.fn.fnamemodify(path, ":h")
end

-- ── Public API ────────────────────────────────────────────────────────────────

---Find the project root for a given file path.
---@param path string  Absolute file or directory path.
---@return string root       Project root, or fallback (cwd/parent directory).
---@return boolean complete  False when a slow folder has not been listed yet, so that `root` is only
---                          a stand-in. Good enough to show; what writes or files something under the
---                          root waits for the answer with `M.settle`.
function M.find(path)
  local dir = dir_of(path)

  local root, complete = find_from(dir)
  if root then return root, complete end

  if _cfg.fallback == "cwd" then return vim.fn.getcwd(), complete end
  return dir, complete
end

---@internal
---Ask `probe` about every one of `dirs` until all have answered, then `cb(true)` with `install`ed
---answers; `cb(false)` when a folder has not answered after `M.SETTLE_LIMIT_MS`.
---@param dirs string[]
---@param probe fun(dir: string, no_wait?: boolean): any, boolean, (FiletreeProjectRootListing|FiletreeProjectRootProbe)?
---@param install fun(answers: table<string, any>): fun()  Makes them count; returns what undoes it.
---@param cb fun(known: boolean)
local function wait_for(dirs, probe, install, cb)
  ---@type table<string, any>
  local answers = {}

  local over = false
  local limit ---@type uv.uv_timer_t?
  ---@param known boolean
  local function finish(known)
    if over then return end
    over = true
    if limit and not limit:is_closing() then limit:close() end
    local restore = known and install(answers) or nil
    local ok, err = xpcall(cb, debug.traceback, known)
    if restore then restore() end
    if not ok then error(err, 0) end
  end

  local function step(no_wait)
    if over then return end
    for _, dir in ipairs(dirs) do
      if answers[dir] == nil then
        local answer, complete, pending = probe(dir, no_wait)
        if not complete then
          limit = limit
            or vim.defer_fn(function()
              finish(false)
            end, M.SETTLE_LIMIT_MS)
          local again = function()
            step(true)
          end
          if pending and pending.said then
            local poll = assert(uv.new_timer())
            poll:start(5, 5, function()
              if not over and not probe_done(pending) then return end
              poll:stop()
              poll:close()
              vim.schedule(again)
            end)
          elseif pending and not pending.done then
            pending.waiters = pending.waiters or {}
            table.insert(pending.waiters, again)
          else
            vim.schedule(again) -- the budget went to folders that have answered
          end
          return
        end
        answers[dir] = answer or false
      end
    end
    finish(true)
  end
  step(false)
end

---Run `cb(true)` once the root of every one of `paths` is known: `M.find` answers completely for them
---while `cb` runs. At once when no folder is slow, else later, without holding up the editor. After
---`M.SETTLE_LIMIT_MS` it is `cb(false)`: the root stays unknown, and nothing may be done that needs it.
---Asking again later is fine, the folder may have answered by then.
---@param paths string[]  Absolute file or directory paths.
---@param cb fun(known: boolean)
function M.settle(paths, cb)
  local dirs = {}
  for _, path in ipairs(paths) do
    dirs[#dirs + 1] = dir_of(path)
  end
  wait_for(dirs, find_from, function(answers)
    local outer = _settled
    _settled = answers
    return function()
      _settled = outer
    end
  end, cb)
end

---`M.settle` for the folders themselves: `cb(true, marked)` with, for each of `dirs`, whether it
---holds a marker. Unlike `M.settle` nothing above them is read.
---@param dirs string[]
---@param cb fun(known: boolean, marked: table<string, boolean>)
function M.settle_marked(dirs, cb)
  local marked = {}
  wait_for(dirs, marked_here, function(answers)
    marked = answers
    return function() end
  end, function(known)
    cb(known, marked)
  end)
end

---Return true when `path` is inside a detectable project root.
---@param path string
---@return boolean
function M.has_root(path)
  return (find_from(dir_of(path))) ~= nil
end

---Add custom root markers at runtime.
---@param markers string[]
function M.add_markers(markers)
  for _, m in ipairs(markers) do
    _cfg.markers[#_cfg.markers + 1] = m
  end
  -- A negative (no-root-found) cache entry could now resolve differently.
  M.clear_cache()
end

-- ── Setup ─────────────────────────────────────────────────────────────────────

---@param config FiletreeProjectRootConfig
---@param _adapter FiletreeAdapter
function M.setup(config, _adapter)
  if not config.enabled then return end
  _cfg = vim.tbl_deep_extend("force", vim.deepcopy(DEFAULTS), config)
end

function M.teardown()
  _cfg.enabled = false
end

return M
