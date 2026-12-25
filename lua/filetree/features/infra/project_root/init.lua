---@module 'filetree.features.infra.project_root'
---@brief Project root detection from a file path.
---@description
--- Walks up the directory tree from a given path looking for root markers.
--- Returns the deepest directory that contains a recognized marker file,
--- or the original directory when no marker is found.
---
--- A glob marker needs a folder's listing, and listing a large folder on a network
--- path takes tens of seconds. The listing therefore runs off the main loop and a
--- walk waits for it only up to `M.LISTING_BUDGET_MS`; a folder that has not
--- answered by then is taken as "no match", and the walk's result is not cached.
--- A later walk picks the answer up once it is there.
---
--- Integrates with cwd_sync: when enabled, open_reveal uses the project root
--- as the tree root instead of the buffer's immediate parent directory.

local M = {}

local uv = vim.uv or vim.loop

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
---`marker_in` is used by the walks above its definition.
local marker_in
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
end

-- ── Listings ──────────────────────────────────────────────────────────────────

---How long one walk waits for folder listings, all of them together.
M.LISTING_BUDGET_MS = 200

---How long `M.settle` waits for slow folders before it gives up (a network drive that is gone).
M.SETTLE_LIMIT_MS = 30000

---@class FiletreeProjectRootListing
---@field done? boolean
---@field handle? uv.uv_fs_t  Set until the entries are read; nil when the folder could not be read.
---@field names? string[]     The entries, kept until a walk has seen every folder it asked about.
---@field waiters? fun()[]    Called on the main loop once the folder has answered (`M.settle`).

---@class FiletreeProjectRootWalk
---@field left integer                   Nanoseconds this walk may still wait.
---@field listed table<string, string[]> Listings this walk has read.
---@field incomplete? boolean            A folder did not answer in time.
---@field no_wait? boolean               Ask, but never hold up the editor for the answer.
---@field pending? FiletreeProjectRootListing  One of the listings that have not answered.

---@internal
---The entries of `dir`, or nil when it has not answered within the walk's budget.
---@param dir string
---@param walk FiletreeProjectRootWalk
---@return string[]?
local function list(dir, walk)
  if walk.listed[dir] then return walk.listed[dir] end

  local request = _listings[dir]
  if not request then
    -- A listing that is never read would only occupy one of libuv's few worker threads.
    -- A walk that does not wait always asks for one: `settle` repeats it until nothing is missing, and
    -- without a new question that would go round in circles.
    if walk.left <= 0 and (walk.pending or not walk.no_wait) then
      walk.incomplete = true
      return nil
    end
    request = {}
    _listings[dir] = request
    local taken = uv.fs_scandir(dir, function(_, handle)
      request.handle = handle
      request.done = true
      for _, waiter in ipairs(request.waiters or {}) do
        vim.schedule(waiter)
      end
      request.waiters = nil
    end)
    -- A request libuv refuses never calls back (on Windows: a name that is not valid UTF-8).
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
  if not request.names then
    local names = {}
    while request.handle do
      local name = uv.fs_scandir_next(request.handle)
      if not name then break end
      names[#names + 1] = name
    end
    request.names = names
    request.handle = nil
  end
  walk.listed[dir] = request.names
  return request.names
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
---Whether `dir` holds an entry that the marker split into `parts` names. The folder is listed
---rather than handed to glob(), which would read its name as a pattern too.
---@param dir string
---@param parts string[]
---@param walk FiletreeProjectRootWalk
---@param i? integer
---@return boolean
local function has_match(dir, parts, walk, i)
  i = i or 1
  if not parts[i] then return true end
  if not parts[i]:find("[*?%[{]") then
    local path = dir .. "/" .. parts[i]
    return uv.fs_stat(path) ~= nil and has_match(path, parts, walk, i + 1)
  end
  local tail = literal_tail(parts[i])
  local fold = vim.o.fileignorecase
  if fold then tail = tail:lower() end
  for _, name in ipairs(list(dir, walk) or {}) do
    local ending = tail == "" or (fold and name:lower() or name):sub(-#tail) == tail
    if ending and matches(name, parts[i]) and has_match(dir .. "/" .. name, parts, walk, i + 1) then
      return true
    end
  end
  return false
end

---Answers of the `M.settle` whose callback is running, folder -> root (false: none). With them the
---callback finds what it waited for even when `cache` is off.
---@type table<string, string|false>?
local _settled = nil

---@internal
---Whether `current` itself holds one of the markers.
---@param current string
---@param walk FiletreeProjectRootWalk
---@return boolean
function marker_in(current, walk)
  for _, marker in ipairs(_cfg.markers) do
    -- Support simple glob patterns like "*.rockspec". Only `marker` is a pattern, `current` is
    -- the name of a real folder and is taken literally.
    if marker:find("*", 1, true) then
      if has_match(current, vim.split(marker, "[/\\]+", { trimempty = true }), walk) then
        return true
      end
    else
      local candidate = current .. "/" .. marker
      if vim.fn.isdirectory(candidate) == 1 or vim.fn.filereadable(candidate) == 1 then
        return true
      end
    end
  end
  return false
end

---@param dir string   Absolute directory path to search from.
---@param no_wait? boolean  Ask for the listings, but do not wait for them.
---@return string?  root      Found root, or nil.
---@return boolean  complete  False when a folder on the way has not answered: the root is a guess.
---@return FiletreeProjectRootListing? pending  A listing the complete answer waits for.
local function find_from(dir, no_wait)
  local settled = _settled and _settled[dir]
  if settled ~= nil then return settled or nil, true end
  if _cfg.cache ~= false then
    local cached = _cache[dir]
    if cached ~= nil then return cached or nil, true end
  end

  local visited = { dir }
  local current = dir
  local prev = nil
  local found = nil
  ---@type FiletreeProjectRootWalk
  local walk = { left = M.LISTING_BUDGET_MS * 1e6, listed = {}, no_wait = no_wait }

  while current ~= prev do
    -- A directory on this walk may already be cached by an earlier walk (a
    -- sibling's, say). Its answer is exactly what continuing from here would
    -- produce, so adopt it instead of re-probing every marker on every ancestor
    -- up to the drive root -- without this, each not-yet-visited sibling in a
    -- big tree re-walked the whole chain (17 markers plus a *.rockspec glob per
    -- level, ~25 ms per sibling on a drive with no project root at all).
    if _cfg.cache ~= false then
      local cached = _cache[current]
      if cached ~= nil then
        found = cached or nil
        break
      end
    end

    if marker_in(current, walk) then found = current end
    if found then break end
    prev = current
    current = vim.fn.fnamemodify(current, ":h")
    if current ~= prev then visited[#visited + 1] = current end
  end

  -- An answer given without having seen every folder is asked for again. What was listed for it
  -- is kept meanwhile: listing it again can take the next walk's whole budget, so that two slow
  -- folders would take turns at it for good.
  if not walk.incomplete then
    for d in pairs(walk.listed) do
      _listings[d] = nil
    end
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
---@return FiletreeProjectRootListing? pending
local function marked_here(dir, no_wait)
  ---@type FiletreeProjectRootWalk
  local walk = { left = M.LISTING_BUDGET_MS * 1e6, listed = {}, no_wait = no_wait }
  local marked = marker_in(dir, walk)
  if marked or not walk.incomplete then
    for d in pairs(walk.listed) do
      _listings[d] = nil
    end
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
---@param probe fun(dir: string, no_wait?: boolean): any, boolean, FiletreeProjectRootListing?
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
          if pending and not pending.done then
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
