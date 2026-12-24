---@module 'filetree.features.infra.project_root'
---@brief Project root detection from a file path.
---@description
--- Walks up the directory tree from a given path looking for root markers.
--- Returns the deepest directory that contains a recognized marker file,
--- or the original directory when no marker is found.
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
---Whether `dir` holds an entry that the marker split into `parts` names. The folder is listed
---rather than handed to glob(), which would read its name as a pattern too.
---@param dir string
---@param parts string[]
---@param i? integer
---@return boolean
local function has_match(dir, parts, i)
  i = i or 1
  if not parts[i] then return true end
  if not parts[i]:find("[*?%[{]") then
    local path = dir .. "/" .. parts[i]
    return uv.fs_stat(path) ~= nil and has_match(path, parts, i + 1)
  end
  local handle = uv.fs_scandir(dir)
  while handle do
    local name = uv.fs_scandir_next(handle)
    if not name then break end
    if matches(name, parts[i]) and has_match(dir .. "/" .. name, parts, i + 1) then return true end
  end
  return false
end

---@param dir string   Absolute directory path to search from.
---@return string?     Found root, or nil.
local function find_from(dir)
  if _cfg.cache ~= false then
    local cached = _cache[dir]
    if cached ~= nil then return cached or nil end
  end

  local visited = { dir }
  local current = dir
  local prev = nil
  local found = nil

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

    for _, marker in ipairs(_cfg.markers) do
      -- Support simple glob patterns like "*.rockspec". Only `marker` is a pattern, `current` is
      -- the name of a real folder and is taken literally.
      if marker:find("*", 1, true) then
        if has_match(current, vim.split(marker, "[/\\]+", { trimempty = true })) then
          found = current
          break
        end
      else
        local candidate = current .. "/" .. marker
        if vim.fn.isdirectory(candidate) == 1 or vim.fn.filereadable(candidate) == 1 then
          found = current
          break
        end
      end
    end
    if found then break end
    prev = current
    current = vim.fn.fnamemodify(current, ":h")
    if current ~= prev then visited[#visited + 1] = current end
  end

  if _cfg.cache ~= false then
    if vim.tbl_count(_cache) >= max_cache_entries() then _cache = {} end
    for _, d in ipairs(visited) do
      _cache[d] = found or false
    end
  end

  return found
end

-- ── Public API ────────────────────────────────────────────────────────────────

---Find the project root for a given file path.
---@param path string  Absolute file or directory path.
---@return string      Project root, or fallback (cwd/parent directory).
function M.find(path)
  local dir = vim.fn.isdirectory(path) == 1 and path or vim.fn.fnamemodify(path, ":h")

  local root = find_from(dir)
  if root then return root end

  if _cfg.fallback == "cwd" then return vim.fn.getcwd() end
  return dir
end

---Return true when `path` is inside a detectable project root.
---@param path string
---@return boolean
function M.has_root(path)
  local dir = vim.fn.isdirectory(path) == 1 and path or vim.fn.fnamemodify(path, ":h")
  return find_from(dir) ~= nil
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
