---@module 'filetree.refs.usage'
--- Batched reference counting: "how often is each of these files referenced,
--- and where?" for a whole set of paths in ONE sweep.
---
--- `filetree.refs.scan` answers that for a single moved path and starts one
--- ripgrep run per (path, provider). That is right for a rename, wrong for a
--- report over a folder of hundreds of screenshots. This module reuses the
--- same provider plans (so "referenced" means exactly what the rest of the
--- engine means by it) but runs each provider's candidate search once with the
--- union of every path's needles, then verifies candidates file by file:
---
---   per provider:  union needles --rg--> candidate files
---   per candidate: per plan whose needle occurs in the file text
---                  -> plan.extract on only the lines holding that needle
---
--- Shared by `:Filetree references`, `:Filetree refs unused` and the `I` node
--- info section.

local registry = require("filetree.refs.registry")
local scan = require("filetree.refs.scan")
local pathutil = require("filetree.refs.pathutil")
local mentions = require("filetree.refs.mentions")
local ftpath = require("filetree.util.path")
local progress = require("filetree.util.progress")
local notify = require("filetree.util.notify").create("[filetree.refs]")

local M = {}

-- Candidate files verified per event-loop tick, so a sweep over a big tree
-- never freezes the editor (same reasoning as `scan`'s walk fallback).
local CHUNK_SIZE = 20

-- A sweep reads far more than one rename's scan does, so its ripgrep run gets
-- at least this long before it is killed (`scan.timeout_ms` is tuned for the
-- single-path case).
local MIN_TIMEOUT_MS = 15000

-- Walk-fallback cap for a sweep (the default `scan.max_files` suits one rename).
local MIN_WALK_FILES = 50000

---@class FiletreeRefUsage
---@field count integer      Number of reference sites (several in one file count several times).
---@field refs  FiletreeRef[]  Sorted by file, line, column.
---@field files string[]     Distinct referencing files, in the order of `refs`.

---@class FiletreeRefUsageMeta
---@field providers     string[]  Providers that took part.
---@field files_scanned integer   Candidate files that were verified.
---@field cancelled     boolean   The user cancelled the progress indicator; results are partial.
---@field incomplete    boolean   References may be missing: the candidate search was cut short (walk fallback capped or
---  cancelled, a folder that cannot be listed), a referrer could not be read, or a provider failed.
---@field unreadable    string[]  Candidate referrers that are there but could not be read, each once.
---@field failed        string[]  Providers that failed, "<provider> for <file>", each once.
---@field timed_out?    integer   The limit in ms a ripgrep run did not finish within.

---@internal
---@param lowered string  Already-lowercased haystack.
---@param needles string[]  Already-lowercased needles.
---@return boolean
local function has_needle(lowered, needles)
  for _, n in ipairs(needles) do
    if lowered:find(n, 1, true) then return true end
  end
  return false
end

---@internal
---@param needles string[]
---@return string[]
local function lowered(needles)
  local out = {}
  for i, n in ipairs(needles) do
    out[i] = n:lower()
  end
  return out
end

---@internal
---Note that references may be missing because of `item`, listed once in `list`.
---@param meta FiletreeRefUsageMeta
---@param list string[]
---@param item string
local function miss(meta, list, item)
  meta.incomplete = true
  if not vim.tbl_contains(list, item) then list[#list + 1] = item end
end

---@internal
---@param meta FiletreeRefUsageMeta
---@param provider string
---@param file string  what it failed for
---@param err any
local function provider_failed(meta, provider, file, err)
  miss(meta, meta.failed, string.format("'%s' for %s", provider, ftpath.relative(file)))
  notify.debug(string.format("provider '%s' failed for %s: %s", provider, file, tostring(err)))
end

---Why `meta` is only a lower bound, naming what could not be read or which provider failed.
---@param meta FiletreeRefUsageMeta
---@return string
function M.blind_reason(meta)
  local parts = {}
  if meta.timed_out then parts[#parts + 1] = scan.timeout_text(meta.timed_out) end
  if #meta.unreadable > 0 then
    parts[#parts + 1] = string.format(
      "%d file(s) could not be read: %s",
      #meta.unreadable,
      mentions.name_some(meta.unreadable)
    )
  end
  if #meta.failed > 0 then
    parts[#parts + 1] = "a reference provider failed: "
      .. table.concat(meta.failed, ", ", 1, math.min(#meta.failed, 5))
  end
  if #parts == 0 then return "too many files, or an unreadable folder" end
  return table.concat(parts, "; ")
end

---@internal
---Verify one candidate file against every plan of its provider group.
---@param group table
---@param file string
---@param out table<string, FiletreeRefUsage>
---@param seen table<string, boolean>
---@param meta FiletreeRefUsageMeta
local function verify_file(group, file, out, seen, meta)
  local lines = scan.search_lines(file)
  if not lines then
    -- what is gone (a dangling link, deleted since the search) holds no references
    if not scan.is_gone(file) then miss(meta, meta.unreadable, file) end
    return
  end
  local text = table.concat(lines, "\n"):lower()

  for _, entry in ipairs(group.plans) do
    -- A file never counts as referencing itself.
    if not pathutil.same(file, entry.path) and has_needle(text, entry.lneedles) then
      for lineno, line in ipairs(lines) do
        if has_needle(line:lower(), entry.lneedles) then
          local ok, found = pcall(entry.plan.extract, file, lineno, line)
          if not ok then
            provider_failed(meta, group.provider.name, file, found)
          else
            for _, r in ipairs(found or {}) do
              local key = table.concat({ entry.path, r.file, r.line, r.col }, "\0")
              if not seen[key] then
                seen[key] = true
                local bucket = out[entry.path].refs
                bucket[#bucket + 1] = r
              end
            end
          end
        end
      end
    end
  end
end

---@internal
---Add the files with unsaved changes to the candidates: a link typed and not saved yet is in no file the
---search reads (a picture pasted into a note would show as unused).
---@param files string[]  Candidates, forward slashes.
---@param exts string[]  Extensions of the provider.
---@param root string  The folder that is searched. The name of a buffer has its folder resolved by Neovim; a link in it
---  leads to one of the asked files only when both are spelled below this root.
local function add_unsaved(files, exts, root)
  local wanted, listed = {}, {}
  for _, e in ipairs(exts) do
    wanted[e:lower()] = true
  end
  for _, file in ipairs(files) do
    listed[file] = true
  end
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local bo = vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf]
    if bo and bo.modified and (bo.buftype == "" or bo.buftype == "acwrite") then
      local file = ftpath.slashify(ftpath.in_root(vim.api.nvim_buf_get_name(buf), root))
      local ext = file:match("%.([%w_]+)$")
      if ext and wanted[ext:lower()] and not listed[file] then
        listed[file] = true
        files[#files + 1] = file
      end
    end
  end
end

---@internal
---Group the plans of every enabled provider: one group per provider holding
---its plans plus the union of their needles and extensions.
---@param paths string[]
---@param root string
---@param cfg FiletreeRefsConfig
---@param meta FiletreeRefUsageMeta
---@return table[]
local function build_groups(paths, root, cfg, meta)
  local refs = require("filetree.refs")
  local groups = {}
  for _, provider in ipairs(registry.enabled(cfg)) do
    local group = { provider = provider, plans = {}, needles = {}, exts = {} }
    local seen_needle, seen_ext = {}, {}
    for _, path in ipairs(paths) do
      local ok, plan = pcall(provider.plan, path, refs.context(path, { root = root }))
      if ok and plan then
        group.plans[#group.plans + 1] =
          { path = path, plan = plan, lneedles = lowered(plan.needles) }
        for _, n in ipairs(plan.needles) do
          local k = n:lower()
          if not seen_needle[k] then
            seen_needle[k] = true
            group.needles[#group.needles + 1] = n
          end
        end
        for _, e in ipairs(plan.extensions) do
          if not seen_ext[e] then
            seen_ext[e] = true
            group.exts[#group.exts + 1] = e
          end
        end
      elseif not ok then
        -- nobody looked for this file's references: none found is no proof
        provider_failed(meta, provider.name, path, plan)
      end
    end
    if #group.plans > 0 then groups[#groups + 1] = group end
  end
  return groups
end

---`M.count` over every one of `roots`, merged: a file is unused only when no root finds a reference.
---A link that is relative to the root of its package is only resolved under that root, one from
---outside the package only under a wider one. So after the first root (the widest) each one is asked
---only about the paths under it, if it holds any. Stops at the first root that leaves the result
---incomplete or cancelled: nothing can be concluded then.
---@param paths string[]
---@param roots string[]
---@param cb fun(by_path: table<string, FiletreeRefUsage>, meta: FiletreeRefUsageMeta)
function M.count_all(paths, roots, cb)
  local first = true
  -- both as the first root answers them
  local by_path = {} ---@type table<string, FiletreeRefUsage>
  local meta ---@type FiletreeRefUsageMeta
  local seen = {}
  local keys = {}
  for _, path in ipairs(paths) do
    keys[path] = pathutil.key(path)
  end

  ---@param root string
  ---@return string[]
  local function below(root)
    local prefix = pathutil.key(root) .. "/"
    local out = vim.tbl_filter(function(path)
      return keys[path]:sub(1, #prefix) == prefix
    end, paths)
    return #out > 0 and out or paths
  end

  ---@param next_path string
  ---@param usage FiletreeRefUsage
  local function add(next_path, usage)
    local into = by_path[next_path]
    for _, r in ipairs(usage.refs) do
      local key = table.concat({ next_path, r.file, r.line, r.col }, "\0")
      if not seen[key] then
        seen[key] = true
        into.refs[#into.refs + 1] = r
        if not vim.tbl_contains(into.files, r.file) then into.files[#into.files + 1] = r.file end
      end
    end
    into.count = #into.refs
  end

  local function step(i)
    M.count(i == 1 and paths or below(roots[i]), { root = roots[i] }, function(found, m)
      if first then
        first, by_path, meta = false, found, m
        for path, usage in pairs(found) do
          for _, r in ipairs(usage.refs) do
            seen[table.concat({ path, r.file, r.line, r.col }, "\0")] = true
          end
        end
      else
        for path, usage in pairs(found) do
          add(path, usage)
        end
        meta.files_scanned = meta.files_scanned + m.files_scanned
        meta.cancelled = meta.cancelled or m.cancelled
        meta.incomplete = meta.incomplete or m.incomplete
        meta.timed_out = meta.timed_out or m.timed_out
        vim.list_extend(meta.unreadable, m.unreadable)
        vim.list_extend(meta.failed, m.failed)
      end
      if meta.cancelled or meta.incomplete or i >= #roots then return cb(by_path, meta) end
      step(i + 1)
    end)
  end
  step(1)
end

---Count the references to every path in `paths`.
---
---`cb(by_path, meta)` receives one `FiletreeRefUsage` per input path (a
---path nobody references still gets an entry with `count = 0`). It always
---runs asynchronously except for an empty `paths`.
---
---Runs regardless of the `refs.enabled` / `refs.on_*` switches, which govern
---the rewrite-on-mutation direction; only `refs.providers` decides which
---languages count, so a report never silently goes blind.
---@param paths string[]  Files (not directories).
---@param opts? { root?: string }
---@param cb fun(by_path: table<string, FiletreeRefUsage>, meta: FiletreeRefUsageMeta)
function M.count(paths, opts, cb)
  opts = opts or {}
  local refs = require("filetree.refs")
  local cfg = refs.config()

  ---@type table<string, FiletreeRefUsage>
  local out = {}
  for _, p in ipairs(paths) do
    out[p] = { count = 0, refs = {}, files = {} }
  end
  ---@type FiletreeRefUsageMeta
  local meta = {
    providers = {},
    files_scanned = 0,
    cancelled = false,
    incomplete = false,
    unreadable = {},
    failed = {},
  }
  if #paths == 0 then return cb(out, meta) end

  local root = opts.root or refs.resolve_root(paths[1])
  local groups = build_groups(paths, root, cfg, meta)
  local scan_cfg = vim.tbl_deep_extend("force", cfg, {
    scan = {
      timeout_ms = math.max((cfg.scan and cfg.scan.timeout_ms) or 0, MIN_TIMEOUT_MS),
      -- A count must not stop at the rename-sized walk cap: that would report
      -- referenced files as unused. (A dead ripgrep falls back to the walk
      -- for every caller, see `filetree.refs.scan`.)
      max_files = math.max((cfg.scan and cfg.scan.max_files) or 0, MIN_WALK_FILES),
      sweep = true,
    },
  })

  local seen = {}

  local function finish()
    for _, u in pairs(out) do
      table.sort(u.refs, function(a, b)
        if a.file ~= b.file then return a.file < b.file end
        if a.line ~= b.line then return a.line < b.line end
        return a.col < b.col
      end)
      local files, in_files = {}, {}
      for _, r in ipairs(u.refs) do
        if not in_files[r.file] then
          in_files[r.file] = true
          files[#files + 1] = r.file
        end
      end
      u.files = files
      u.count = #u.refs
    end
    cb(out, meta)
  end

  local session = scan.new_session()
  local gi = 0
  local function next_group()
    gi = gi + 1
    local group = groups[gi]
    if not group then return finish() end
    meta.providers[#meta.providers + 1] = group.provider.name

    scan.candidates(
      root,
      group.needles,
      group.exts,
      scan_cfg,
      function(files, incomplete, timed_out)
        if incomplete then meta.incomplete = true end
        meta.timed_out = meta.timed_out or timed_out
        add_unsaved(files, group.exts, root)
        local total = #files
        local h = total > CHUNK_SIZE
            and progress.create({ title = "[filetree.refs] " .. group.provider.name })
          or nil
        local i = 0

        local function step()
          if h and h.cancelled then
            meta.cancelled = true
            return finish()
          end
          local last = math.min(i + CHUNK_SIZE, total)
          for j = i + 1, last do
            verify_file(group, files[j], out, seen, meta)
          end
          meta.files_scanned = meta.files_scanned + (last - i)
          i = last
          if h then h:update({ text = "counting references…", current = i, total = total }) end
          if i < total then return vim.schedule(step) end
          if h then h:finish(string.format("%d file(s) checked", total)) end
          next_group()
        end

        step()
      end,
      session
    )
  end

  next_group()
end

return M
