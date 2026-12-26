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
---   4. no file so much as names it either, apart from links that lead to
---      another file (`filetree.refs.mentions`: other file types, syntaxes no
---      provider reads, unsaved buffers);
---   5. both searches could look everywhere. One that was cut short, could not
---      read a file or a folder, or did not cover the asset at all proves
---      nothing: the asset is kept, with `keep_reason` saying why.
--- What is searched is the project, or the git repository around it.
--- What passes is compared once more right before it is deleted (`M.unchanged`).
---
--- Reads no shared `refs` config itself — `roots`/`extensions` are passed in
--- per call (falling back to the built-in defaults below);
--- `filetree.refs.outgoing_assets` fills them in from the configured
--- `outgoing_assets` block.

local outgoing = require("filetree.refs.outgoing")
local pathutil = require("filetree.refs.pathutil")
local mentions = require("filetree.refs.mentions")
local settled = require("filetree.refs.settled")
local delete_scope = require("filetree.refs.delete_scope")
local scan = require("filetree.refs.scan")
local symlink = require("filetree.util.symlink")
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

-- The two searches that prove an asset to be an orphan open every file of the project, at the same time,
-- and one that is cut off keeps every asset. They get at least this long, whatever `refs.scan.timeout_ms`
-- (tuned for a rename) says: on 12.500 files both together took 5 s, so 3 s never offered anything.
M.MIN_SEARCH_TIMEOUT_MS = 30000
-- After this long without a result, the user is told that the question is still to come.
M.STILL_CHECKING_MS = 1000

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
  return "a link leads it outside the assets folder, to " .. real
end

---@internal
---Whether the reference search under `root` can have seen who links to `resolved`. It cannot when the
---file lies outside (`refs.scan.root = "cwd"` and a file from elsewhere, or a linked folder leading
---out of the project): finding nothing there says nothing. Where it is on disk counts, not how the
---path is written.
---@param resolved string
---@param root string
---@return boolean
local function searched(resolved, root)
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
    -- moving a file sets it: another file put there can agree in all the rest (rounded number, size, times)
    ctime = stat.ctime,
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

---@internal
---Why a finished search may have missed references, nil when it saw everything.
---@param refs table  `filetree.refs`
---@param result FiletreeRefScanResult
---@return string?
local function blind_spot(refs, result)
  if result.failed then
    return "a reference provider failed: "
      .. table.concat(result.failed, ", ", 1, math.min(#result.failed, 5))
  end
  if result.timed_out then return scan.timeout_text(result.timed_out) end
  if result.incomplete then
    return "the reference search could not look everywhere (cut short, or an unreadable folder)"
  end
  local unreadable = refs.unreadable_files(result)
  if #unreadable == 0 then return nil end
  return string.format(
    "the reference search could not read %d file(s): %s",
    #unreadable,
    mentions.name_some(unreadable)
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
---@param cfg FiletreeRefsConfig  its ripgrep limit at least `MIN_SEARCH_TIMEOUT_MS`
---@param cb fun(referenced_by: table<string, string[]>, blind: string?)  asset path -> referencing
---  files. `blind`: why the search may have missed some; then an empty list proves nothing.
local function still_referenced_batch(asset_paths, exclude_file, root, cfg, cb)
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
  refs.scan(asset_paths, { op = "delete", root = root, mode = "auto", cfg = cfg }, function(result)
    -- Each `FiletreeRef.source` is the exact asset path its provider plan
    -- was built for (see `providers/markdown.lua`'s `plan`), so one merged
    -- scan result still resolves back to the specific asset it's about.
    local seen = {}
    local excluded = uv.fs_realpath(exclude_file)
    for _, r in ipairs(result.refs) do
      local bucket = r.source and by_asset[r.source]
      local own = pathutil.same(r.file, exclude_file)
        or (excluded ~= nil and pathutil.same(uv.fs_realpath(r.file) or r.file, excluded))
      if bucket and not own then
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

---@internal
---`M.classify` once the project root of `path` is certain.
---@param path string
---@param opts { root?: string, roots?: string[], extensions?: string[] }
---@param cb fun(candidates: FiletreeAssetCandidate[])
---@param widest string?  The outermost marked folder around `path`, searched instead of its root
---@param unprojected boolean?  No marked folder holds `path`: nothing can be proven unused
local function classify_now(path, opts, cb, widest, unprojected)
  local roots = opts.roots or M.DEFAULT_ROOTS
  local extensions = opts.extensions or M.DEFAULT_EXTENSIONS

  if symlink.is_link(path) then return cb({}) end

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
    -- a package inside a larger project does not see who else there uses its files
    local search_root = opts.root or widest or root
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
          if not why and not searched(link.resolved, search_root) then
            why = "it lies outside the folder that is searched for references, "
              .. ftpath.relative(search_root)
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

    local function done()
      local deletable, kept = M.split(candidates)
      M.report_kept(kept)
      -- what is offered was judged without these folders
      local unread = #deletable > 0 and scan.unread_note(search_root)
      if unread then notify.info("Links in some folders are not followed, " .. unread) end
      cb(candidates)
    end

    if #asset_candidates == 0 then return done() end

    local asset_paths = {}
    for _, c in ipairs(asset_candidates) do
      asset_paths[#asset_paths + 1] = c.resolved
    end

    local by_asset, blind, found, unsearched
    local pending = 2
    vim.defer_fn(function()
      if pending > 0 then
        notify.info(
          "Still checking whether the linked assets are used elsewhere, nothing is deleted yet"
        )
      end
    end, M.STILL_CHECKING_MS)
    local function judge()
      pending = pending - 1
      if pending > 0 then return end
      -- the one that names the folder or file, when there is one
      local missed = unprojected and delete_scope.no_project_text(search_root)
        or unsearched and "the reference search could not look everywhere: " .. unsearched
        or blind
      for _, c in ipairs(asset_candidates) do
        local hits = found[c.resolved] or { linked = {}, named = {} }
        local by, listed = {}, {}
        for _, list in ipairs({ by_asset[c.resolved] or {}, hits.linked }) do
          for _, file in ipairs(list) do
            local key = ftpath.slashify(file)
            if not listed[key] then
              listed[key] = true
              by[#by + 1] = file
            end
          end
        end
        c.referenced_by = by
        -- `still_referenced` also for "cannot be ruled out": every consumer buckets on it, and
        -- only a proven orphan may be deleted.
        local why
        if #by == 0 and #hits.named > 0 then
          why = "its name appears where no link can be followed, in "
            .. mentions.name_some(hits.named)
        elseif #by == 0 then
          why = missed
        end
        c.keep_reason = why
        c.still_referenced = #by > 0 or why ~= nil
      end
      done()
    end

    local cfg = require("filetree.refs").config()
    local timeout = math.max(cfg.scan and cfg.scan.timeout_ms or 0, M.MIN_SEARCH_TIMEOUT_MS)
    cfg = vim.tbl_deep_extend("force", cfg, { scan = { rg_timeout_ms = timeout } })
    still_referenced_batch(asset_paths, path, search_root, cfg, function(referrers, why)
      by_asset, blind = referrers, why
      judge()
    end)
    mentions.search(asset_paths, {
      doc = path,
      root = search_root,
      link_root = root,
      cfg = cfg,
    }, function(hits, why)
      found, unsearched = hits, why
      judge()
    end)
  end)
end

---Classify the outgoing links of `path` (the file about to be deleted).
---Runs the outgoing scan itself, then for every link that resolves to an
---existing file, checks root + extension; only candidates passing both go
---through the (comparatively expensive) incoming-safety recheck.
---
---A `path` that is itself a symlink takes nothing along: only the link goes, the document stays.
---
---A link whose target does not currently exist on disk is left out of the
---result entirely — there is no file to cascade-delete for it, and it is
---`filetree.refs.outgoing`'s job, not this classifier's, to surface a
---dangling link.
---
---In a slow folder the project root is not known at once. Searched under its stand-in, an asset
---linked from the rest of the project would pass as an orphan: nothing is judged before the root is
---certain, and when it stays unknown `cb` gets no candidate at all.
---@param path string
---@param opts? { root?: string, roots?: string[], extensions?: string[] }
---@param cb fun(candidates: FiletreeAssetCandidate[])
function M.classify(path, opts, cb)
  opts = opts or {}
  if opts.root then return classify_now(path, opts, cb) end
  local function unknown()
    notify.warn(
      string.format(
        "A folder does not answer: the assets %s links to were not checked, none is offered",
        ftpath.relative(path)
      )
    )
    cb({})
  end
  local waiting =
    "A folder of this project answers slowly: the linked assets are checked once it is known"
  local dir = ftpath.parent(path)
  delete_scope.run({ dir }, function(chain)
    if not chain then return unknown() end
    local widest = delete_scope.outermost(dir, chain)
    local unprojected = delete_scope.unprojected({ dir }, chain)
    settled.run({ path }, function(known)
      if not known then return unknown() end
      classify_now(path, opts, cb, widest, unprojected)
    end, waiting)
  end, waiting)
end

---Say which assets are not offered, and why: linked from which file, or not provably an orphan. Here
---and not in a dialog, so every consumer's user hears it.
---@param kept FiletreeAssetCandidate[]
function M.report_kept(kept)
  local referenced, reasons, by_reason = {}, {}, {}
  for _, c in ipairs(kept) do
    local why = c.keep_reason
    if not why then
      referenced[#referenced + 1] = c
    else
      if not by_reason[why] then
        reasons[#reasons + 1] = why
        by_reason[why] = {}
      end
      table.insert(by_reason[why], c)
    end
  end
  if #referenced > 0 then
    local parts = {}
    for _, c in ipairs(referenced) do
      parts[#parts + 1] = string.format(
        "%s (linked from %s)",
        M.basenames({ c })[1],
        mentions.name_some(c.referenced_by)
      )
    end
    notify.info(
      string.format(
        "%d asset(s) still referenced elsewhere, left alone: %s",
        #referenced,
        table.concat(parts, ", ")
      )
    )
  end
  for _, why in ipairs(reasons) do
    notify.warn(
      string.format(
        "%d asset(s) kept, %s: %s",
        #by_reason[why],
        why,
        table.concat(M.basenames(by_reason[why]), ", ")
      )
    )
  end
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
