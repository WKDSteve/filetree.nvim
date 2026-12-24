---@module 'filetree.refs.assets'
--- Classifier for the cascade-delete-assets feature — step 2: given the
--- outgoing links `filetree.refs.outgoing` found in a file that is about to be
--- deleted, decide which of them are actually safe to offer for deletion.
---
--- "Safe" means all of:
---   1. the target resolves under a configured assets root, and still does once
---      every symlink and junction on the way is followed;
---   2. its extension is on an allowlist (never a denylist — an unknown
---      extension must never be offered by accident);
---   3. no OTHER surviving file still links to it — reusing the same
---      incoming-scan primitive the rest of the engine already has
---      (`filetree.refs`'s own `scan`), just without `for_delete`'s
---      `delete_target` filtering, since "is this referenced at all" is a
---      broader question than "which refs need a dangling-link marker";
---   4. that search could look everywhere. One that was cut short, could not
---      read a file or a folder, or did not cover the asset at all proves
---      nothing: the asset is kept, with `keep_reason` saying why.
--- What passes is compared once more right before it is deleted (`M.unchanged`).
---
--- Reads no shared `refs` config itself — `roots`/`extensions` are passed in
--- per call (falling back to the built-in defaults below);
--- `filetree.refs.outgoing_assets` fills them in from the configured
--- `outgoing_assets` block.

local outgoing = require("filetree.refs.outgoing")
local pathutil = require("filetree.refs.pathutil")
local ftpath = require("filetree.util.path")
local notify = require("filetree.util.notify").create("[filetree.refs]")

local uv = vim.uv or vim.loop

local M = {}

-- `images.nvim`'s `paste.dir` default —
-- matched deliberately rather than inventing a second convention for the
-- same folder.
M.DEFAULT_ROOTS = { "assets" }

-- Image/video/binary-attachment shapes only. Deliberately excludes `pdf`
-- from the default (a linked PDF is often a real document, not a disposable
-- screenshot) — configurable via `opts.extensions`, not baked in here.
M.DEFAULT_EXTENSIONS = { "png", "jpg", "jpeg", "gif", "svg", "webp", "bmp", "ico", "mp4", "mov" }

-- `FiletreeAssetCandidate` is declared in `@types/refs.lua`, alongside the
-- rest of the reference engine's shared shapes — not re-declared here.

---@internal
---The folders among `roots` that `resolved` lies under, as written: each one tried first relative to
---`linking_file`'s own directory (the per-doc-folder convention `images.nvim`'s `paste.dir` already
---uses), then relative to the project `root`.
---@param resolved string
---@param linking_file string
---@param root string
---@param roots string[]
---@return string[] dirs  empty: not an asset by its location
local function roots_above(resolved, linking_file, root, roots)
  local out = {}
  for _, r in ipairs(roots) do
    local near = pathutil.abs(ftpath.parent(linking_file) .. "/" .. r)
    if pathutil.under(resolved, near) then out[#out + 1] = near end
    if root and root ~= "" then
      local far = pathutil.abs(root:gsub("/+$", "") .. "/" .. r)
      if pathutil.under(resolved, far) then out[#out + 1] = far end
    end
  end
  return out
end

---@internal
---Why `resolved`, under `dirs` as written, is not under any of them on disk: a symlink or junction on
---the way leads out. nil when it is inside one.
---@param resolved string
---@param dirs string[]
---@return string?
local function leads_outside(resolved, dirs)
  local real = uv.fs_realpath(resolved)
  if not real then return "its real location cannot be resolved" end
  for _, dir in ipairs(dirs) do
    local real_dir = uv.fs_realpath(dir)
    if real_dir and pathutil.under(real, real_dir) and not pathutil.same(real, real_dir) then
      return nil
    end
  end
  return "a link leads it outside the assets folder"
end

---@internal
---Whether the reference search under `root` can have seen who links to `resolved`. It cannot when the
---asset lies outside (`refs.scan.root = "cwd"` and a file from elsewhere): finding nothing there says
---nothing.
---@param resolved string
---@param root string
---@return boolean
local function searched(resolved, root)
  if pathutil.under(resolved, root) then return true end
  local real, real_root = uv.fs_realpath(resolved), uv.fs_realpath(root)
  return real ~= nil and real_root ~= nil and pathutil.under(real, real_root)
end

---What lies at `path` and where it leads: two equal answers mean nothing was swapped or rewritten in
---between. `lstat`, so a symlink answers for itself.
---@param path string
---@return FiletreeAssetIdentity?
function M.identity(path)
  local stat = uv.fs_lstat(path)
  local real = stat and uv.fs_realpath(path)
  if not stat or not real then return nil end
  return {
    type = stat.type,
    dev = stat.dev,
    ino = stat.ino,
    size = stat.size,
    mtime = stat.mtime,
    birthtime = stat.birthtime,
    real = real,
  }
end

---Whether `candidate` is still what was classified. To be asked right before it is deleted.
---@param candidate FiletreeAssetCandidate
---@return boolean ok, string? why
function M.unchanged(candidate)
  if not candidate.identity then return false, "it was never looked at" end
  local now = M.identity(candidate.resolved)
  if not now then return false, "it cannot be looked at any more" end
  if not vim.deep_equal(now, candidate.identity) then
    return false, "it changed after it was checked"
  end
  return true
end

---@internal
---@param resolved string
---@param extensions string[]
---@return boolean
local function extension_allowed(resolved, extensions)
  local ext = resolved:match("%.([%w_]+)$")
  if not ext then return false end
  ext = ext:lower()
  for _, e in ipairs(extensions) do
    if e:lower() == ext then return true end
  end
  return false
end

-- How many unreadable files `blind_spot` names.
local MAX_NAMED = 3

---@internal
---Why a finished search may have missed references, nil when it saw everything.
---@param refs table  `filetree.refs`
---@param result FiletreeRefScanResult
---@return string?
local function blind_spot(refs, result)
  if result.incomplete then
    return "the reference search could not look everywhere (cut short, or an unreadable folder)"
  end
  local unreadable = refs.unreadable_files(result)
  if #unreadable == 0 then return nil end
  local names = {}
  for i = 1, math.min(#unreadable, MAX_NAMED) do
    names[i] = ftpath.relative(unreadable[i])
  end
  if #unreadable > MAX_NAMED then names[#names + 1] = "…" end
  return string.format(
    "the reference search could not read %d file(s): %s",
    #unreadable,
    table.concat(names, ", ")
  )
end

---@internal
---Every OTHER file (not `exclude_file`, the one being deleted) that
---currently references any of `asset_paths` — the incoming-safety recheck,
---batched into ONE scan for the whole set of candidates rather than one
---full-project scan per asset (a file linking N images used to fire N
---concurrent scans on every delete). Reuses `filetree.refs`'s own scan
---primitive directly rather than `for_delete`: this asks "is it referenced
---at all", a broader question than `for_delete`'s "which refs need a
---dangling-link marker" (which only providers with `delete_target` —
---markdown alone — take part in).
---@param asset_paths string[]
---@param exclude_file string
---@param root string  Same search root `classify` already resolved for the
---                     root-containment check — passed through explicitly so
---                     this scan doesn't re-resolve it (and risk resolving to
---                     something else) from any one asset's own path.
---@param cb fun(referenced_by: table<string, string[]>, blind: string?)  asset path -> referencing
---  files. `blind`: why the search may have missed some; then an empty list proves nothing.
local function still_referenced_batch(asset_paths, exclude_file, root, cb)
  if #asset_paths == 0 then return cb({}) end

  local by_asset = {}
  for _, p in ipairs(asset_paths) do
    by_asset[p] = {}
  end

  local refs = require("filetree.refs")
  -- `mode = "auto"` forces this scan to run regardless of the main
  -- `refs.enabled`/`refs.on_delete` switch: this is `outgoing_assets`' own
  -- safety recheck, gated by the caller already having established that
  -- `outgoing_assets` itself is active (see `outgoing_assets_mode`) — it must
  -- not silently go blind just because the UNRELATED incoming-refs direction
  -- is configured "off".
  refs.scan(asset_paths, { op = "delete", root = root, mode = "auto" }, function(result)
    -- Each `FiletreeRef.source` is the exact asset path its provider plan
    -- was built for (see `providers/markdown.lua`'s `plan`), so one merged
    -- scan result still resolves back to the specific asset it's about.
    local seen = {}
    for _, r in ipairs(result.refs) do
      local bucket = r.source and by_asset[r.source]
      if bucket and not pathutil.same(r.file, exclude_file) then
        local key = r.source .. "\0" .. r.file
        if not seen[key] then
          seen[key] = true
          bucket[#bucket + 1] = r.file
        end
      end
    end
    cb(by_asset, blind_spot(refs, result))
  end)
end

---Classify the outgoing links of `path` (the file about to be deleted).
---Runs the outgoing scan itself, then for every link that resolves to an
---existing file, checks root + extension; only candidates passing both go
---through the (comparatively expensive) incoming-safety recheck.
---
---A link whose target does not currently exist on disk is left out of the
---result entirely — there is no file to cascade-delete for it, and it is
---`filetree.refs.outgoing`'s job, not this classifier's, to surface a
---dangling link.
---@param path string
---@param opts? { root?: string, roots?: string[], extensions?: string[] }
---@param cb fun(candidates: FiletreeAssetCandidate[])
function M.classify(path, opts, cb)
  opts = opts or {}
  local roots = opts.roots or M.DEFAULT_ROOTS
  local extensions = opts.extensions or M.DEFAULT_EXTENSIONS

  outgoing.scan(path, opts, function(links, unreadable)
    if unreadable then
      notify.warn(
        string.format(
          "%s could not be read: the assets it links to were not checked, none is offered",
          ftpath.relative(path)
        )
      )
    end
    local root = opts.root or outgoing.resolve_root(path)
    local candidates = {}
    local asset_candidates = {}
    -- One candidate per file: `outgoing.scan` returns one entry per link occurrence, and a file
    -- linked twice would otherwise be offered twice (and trashed twice, the second time with a
    -- "path does not exist" warning). The first link stays, it is the one shown.
    local seen = {}

    for _, link in ipairs(links) do
      local key = link.exists and pathutil.key(link.resolved)
      if key and not seen[key] then
        seen[key] = true
        local dirs = roots_above(link.resolved, path, root, roots)
        local is_asset = #dirs > 0 and extension_allowed(link.resolved, extensions)

        ---@type FiletreeAssetCandidate
        local candidate = vim.tbl_extend("force", {}, link)
        candidate.is_asset = is_asset
        candidate.still_referenced = false
        candidate.referenced_by = {}
        candidates[#candidates + 1] = candidate

        if is_asset then
          -- taken before the search: what changes from here on is noticed by `M.unchanged`
          candidate.identity = M.identity(link.resolved)
          local why = leads_outside(link.resolved, dirs)
          if not why and not searched(link.resolved, root) then
            why = "it lies outside the folder that is searched for references"
          end
          if not why and not candidate.identity then why = "it cannot be looked at" end
          if why then
            candidate.still_referenced, candidate.keep_reason = true, why
          else
            asset_candidates[#asset_candidates + 1] = candidate
          end
        end
      end
    end

    if #asset_candidates == 0 then return cb(candidates) end

    local asset_paths = {}
    for _, c in ipairs(asset_candidates) do
      asset_paths[#asset_paths + 1] = c.resolved
    end

    still_referenced_batch(asset_paths, path, root, function(by_asset, blind)
      for _, c in ipairs(asset_candidates) do
        local by = by_asset[c.resolved] or {}
        c.referenced_by = by
        -- `still_referenced` also for "cannot be ruled out": every consumer buckets on it, and
        -- only a proven orphan may be deleted.
        c.keep_reason = #by == 0 and blind or nil
        c.still_referenced = #by > 0 or blind ~= nil
      end
      cb(candidates)
    end)
  end)
end

---Split classified candidates into what's actually safe to delete vs. what
---is being kept back: some OTHER surviving file still references it, or that could not be ruled out
---(`keep_reason`).
---Every consumer of `refs.outgoing_assets` (filetree's own trash dialog,
---fileops.nvim's soft integration) needs exactly this bucketing, so it lives
---here once rather than being re-derived at each call site.
---@param candidates FiletreeAssetCandidate[]
---@return FiletreeAssetCandidate[] deletable, FiletreeAssetCandidate[] kept
function M.split(candidates)
  local deletable, kept = {}, {}
  for _, c in ipairs(candidates) do
    if c.is_asset then
      if c.still_referenced or c.keep_reason then
        kept[#kept + 1] = c
      else
        deletable[#deletable + 1] = c
      end
    end
  end
  return deletable, kept
end

---Basenames of `assets`, for a notify line — full paths would be noise once
---there is more than one.
---@param assets FiletreeAssetCandidate[]
---@return string[]
function M.basenames(assets)
  local out = {}
  for _, c in ipairs(assets) do
    out[#out + 1] = vim.fn.fnamemodify(c.resolved, ":t")
  end
  return out
end

return M
