---@module 'filetree.features.ui.size_info'
---@brief Show file and directory sizes as eol extmarks on tree nodes.
---@description
--- File sizes come from vim.uv.fs_stat() (fast, synchronous per node).
--- Directory sizes are computed asynchronously: by the own tree's helper
--- process when it runs (`native.fs.helper`, one walk in that process),
--- else via `du -sk` (POSIX) or PowerShell Get-ChildItem (Windows), since
--- walking a full directory tree is slow. Sizes are cached, each entry expiring after a bound so a size
--- measured once does not stay frozen for the rest of the session -- files
--- (`file_ttl_ms`) expire quickly since fs_stat is cheap to redo;
--- directories (`dir_ttl_ms`) expire far less often since re-measuring
--- means spawning another `du`/Get-ChildItem walk.
---
--- Display examples:  4.2 KB   1.3 MB   128 B   (dir: 23 MB)
---
--- Refresh triggers:
---   - Tree BufEnter and CursorHold inside the tree buffer: re-render;
---     re-measures whatever a node's cache entry has since expired.
---   - BufWritePost on any buffer: invalidates that one path's cache entry
---     immediately, instead of waiting out the TTL.
---   - :Filetree size refresh: clears every entry unconditionally.

local bufevents = require("filetree.util.bufevents")
local au = require("filetree.util.autocmd")
local bufutil = require("filetree.util.buffer")
local pathutil = require("filetree.util.path")
local M = {}

---@type FiletreeSizeInfoConfig
local DEFAULTS = {
  enabled = false,
  show_files = true,
  show_dirs = true,
  hl_group = "Comment",
  dir_async = true, -- use du for dirs (async; may be slow on large trees)
  file_ttl_ms = 5000, -- how long a file's size is served from the cache
  dir_ttl_ms = 60000, -- the same for a folder's size; measuring it again is a walk
}

---@type FiletreeSizeInfoConfig
local _cfg = vim.deepcopy(DEFAULTS)

---Option schema (see `filetree.config.schema`): exactly what
---`features.size_info` accepts. Keep it in step with the keys this module reads;
---`TESTS/config_schema.lua` fails when it drifts.
---@type FiletreeSchema
M.SCHEMA = {
  show_files = "boolean",
  show_dirs = "boolean",
  hl_group = "string",
  dir_async = "boolean",
  -- not below a second: an entry that has expired again by the next redraw is measured, drawn and
  -- measured again without end
  file_ttl_ms = { "number", min = 1000 },
  dir_ttl_ms = { "number", min = 1000 },
}

---@type FiletreeAdapter?
local _adapter = nil

---@type integer  extmark namespace
local _ns = -1

-- A node's size can change from outside this Neovim session entirely (a
-- build growing the file, `git pull`, another process writing to it) with no
-- event filetree would ever see, so "cached forever" has no defined point at
-- which it becomes wrong -- PERF-42. TTL + an explicit invalidation trigger,
-- same shape as util/buffer.lua's validity cache: a TTL bounds the staleness
-- of everything, and BufWritePost below clears the one path that has a
-- precise "it just changed" signal instead of waiting out the TTL.
---@type table<string, {value:string, timestamp:number}>  abs_path → cached size + when
local _cache = {}

-- Two TTLs, not one: a file's size comes from a synchronous fs_stat() (cheap
-- to redo, so a short bound is fine), while a directory's size comes from
-- spawning `du`/Get-ChildItem over the whole subtree (potentially the exact
-- slow walk "cached forever" was originally chosen to avoid paying more than
-- once, see the PERF-42 note above). Re-using the file TTL for directories
-- turned ordinary CursorHold-driven browsing into a recurring subprocess
-- spawn per visible, TTL-expired directory -- every render pass more than
-- the TTL after the last one re-triggers every stale entry at once, and
-- default 'updatetime' (4000ms) already sits below a 5s TTL. The default
-- `dir_ttl_ms` is long enough that normal browsing doesn't repeatedly re-walk
-- the same directories, while still eventually catching up to an external change.

-- Cache keys are normalized to forward-slash (pathutil.slashify) before every
-- lookup/store. Adapter node.path is native-separator (backslash on Windows,
-- see adapter/neotree.lua's key_of() and the matching comments in
-- adapter/nvimtree.lua and adapter/netrw.lua), while the BufWritePost
-- invalidation path comes from vim.api.nvim_buf_get_name(), which is
-- forward-slash on that same platform. Without a shared normalized form, a
-- write's invalidation silently misses the entry a render created.
---@param path string
---@param ttl number  milliseconds; `file_ttl_ms` or `dir_ttl_ms` depending on node type
---@return string?
local function cache_get(path, ttl)
  local key = pathutil.slashify(path)
  local entry = _cache[key]
  if not entry then return nil end
  if (vim.uv or vim.loop).now() - entry.timestamp >= ttl then
    _cache[key] = nil
    return nil
  end
  return entry.value
end

---@param path string
---@param value string
local function cache_set(path, value)
  _cache[pathutil.slashify(path)] = { value = value, timestamp = (vim.uv or vim.loop).now() }
end

---@param path string
local function cache_invalidate(path)
  -- Neovim 0.13 names the buffer of a folder with a trailing slash; the key has none
  _cache[(pathutil.slashify(path):gsub("(.)/$", "%1"))] = nil
end

-- ── Formatting ────────────────────────────────────────────────────────────────

-- Delegates to lib.lua.strings.format.format_bytes, which also handles
-- TB/PB (this module's own version capped out at GB, growing digits
-- unbounded beyond that).
local function fmt_bytes(n)
  return require("lib.lua.strings.format").format_bytes(tonumber(n) or 0)
end

-- ── Async dir size ────────────────────────────────────────────────────────────

local _pending = {} ---@type table<string, boolean>

---The size through the helper process of the own tree (`filetree.native.fs.helper`): one walk in
---that process, no process per folder. False when there is no helper to ask.
---@param path string
---@param callback fun(bytes: integer|nil)
---@return boolean asked
local function query_dir_size_helper(path, callback)
  local ok, helper = pcall(require, "filetree.native.fs.helper")
  if not ok or not helper.available() then return false end
  local gen = helper.request("size", (path:gsub("\\", "/")), function(kind, payload)
    vim.schedule(function()
      _pending[path] = nil
      if kind == "size" and type(payload) == "table" and type(payload.bytes) == "number" then
        cache_set(path, fmt_bytes(payload.bytes))
        M._render()
        callback(payload.bytes)
      elseif kind == "lost" then
        -- the helper ended on the way: the same folder the way it is done without one
        M._query_dir_size(path, callback)
      else
        callback(nil)
      end
    end)
    return false
  end)
  return gen ~= nil
end

-- ── The queue for a process per folder ───────────────────────────────────────
--
-- Without the helper every folder size is a process of its own, and starting one is not free: on
-- Windows the start of a PowerShell blocks the main loop for about 50 ms. Measured 2026-11-17
-- (STEVESPC, helper off, the 33 folders of C:\ asked at once, as a screen of rows does): every start
-- ran at once, the main loop stood still for 1.6 s, 33 PowerShell walks ran side by side and the last
-- needed more than 90 s. Scrolling with j/k felt stuck, and the cursor then jumped the keys that
-- had piled up. So the starts are queued:
--   - at most `max_running` processes at a time, and one start per turn of the loop, so a key
--     waits for one start at most;
--   - no start while the cursor moves in a tree: `quiet_ms` after the last move (or the last ask);
--   - a folder that left the screen before its turn is dropped (asked again when it comes back);
--   - the answers of one burst are drawn once (`render_ms`).
-- The helper process takes none of this: its requests are messages on an open pipe.

---@private tuning, exposed for TESTS/size_info_queue_spec.lua
M._queue_opts = { max_running = 2, quiet_ms = 200, render_ms = 50 }

---@class FiletreeSizeQueueItem
---@field path string
---@field key string  slashified, for the visibility check
---@field callback fun(bytes: integer|nil)
---@field droppable boolean  asked by a drawn row: dropped once that row left the screen

local uv = vim.uv or vim.loop

---@type { list: FiletreeSizeQueueItem[], running: integer, last_activity: integer, pump_due: boolean, render_due: boolean }
local Q = { list = {}, running = 0, last_activity = 0, pump_due = false, render_due = false }

---Draw the column again once for every answer that arrives within `render_ms`.
local function request_render()
  if Q.render_due then return end
  Q.render_due = true
  vim.defer_fn(function()
    Q.render_due = false
    M._render()
  end, M._queue_opts.render_ms)
end

---The cursor moved in a tree or a row asked for a size: no process starts for `quiet_ms`.
function M._activity()
  Q.last_activity = uv.hrtime()
end

---The paths of the rows on screen in every tree window of this tab (slashified), or nil when that
---cannot be said: the backend cannot name the node of a line, or no window of this tab shows a
---tree (then nothing is dropped; the rows were asked for by someone).
---@return table<string, true>|nil
function M._visible_paths()
  local adapter = _adapter
  if not adapter or not adapter.get_node_at_line then return nil end
  local seen, windows = {}, 0
  -- The adapter's own buffer is the tree this feature was set up with: when it names one, only the
  -- windows that show it count (a leftover buffer with a tree filetype says nothing about these
  -- rows). Only without one does any tree buffer count.
  local own = adapter.get_bufnr and adapter.get_bufnr() or nil
  if own and not vim.api.nvim_buf_is_valid(own) then own = nil end
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local buf = vim.api.nvim_win_get_buf(win)
    if (own and buf == own) or (not own and bufutil.is_tree_buffer(buf)) then
      windows = windows + 1
      local first = vim.fn.line("w0", win)
      local last = vim.fn.line("w$", win)
      for lnum = first, last do
        local node = adapter.get_node_at_line(buf, lnum - 1)
        if node and node.path then seen[pathutil.slashify(node.path)] = true end
      end
    end
  end
  if windows == 0 then return nil end
  return seen
end

local pump

---@param delay_ms integer
local function schedule_pump(delay_ms)
  if Q.pump_due then return end
  Q.pump_due = true
  vim.defer_fn(pump, math.max(0, math.floor(delay_ms)))
end

---@param item FiletreeSizeQueueItem
local function start(item)
  local path = item.path
  local cmd
  if vim.fn.has("win32") == 1 then
    cmd = {
      "powershell",
      "-NoProfile",
      "-Command",
      string.format(
        "(Get-ChildItem -Recurse -Force -LiteralPath '%s' -ErrorAction SilentlyContinue | Measure-Object -Sum Length).Sum",
        require("lib.nvim.cross.powershell").escape_single(path)
      ),
    }
  else
    -- `-sk`, not `-sb`: `-b` is a GNU extension. On macOS and the BSDs `du`
    -- rejects it, the process exits non-zero, and the size silently never
    -- appears -- no error, just a column that stays empty forever. `-sk` is
    -- POSIX and reports kibibytes, which after formatting is invisible: a
    -- directory shown as "4.2 MB" does not change by being rounded to the
    -- kibibyte.
    cmd = { "du", "-sk", path }
  end

  Q.running = Q.running + 1
  local ok, err = pcall(
    require("filetree.util.live_procs").spawn,
    cmd,
    { text = true },
    vim.schedule_wrap(function(result)
      Q.running = Q.running - 1
      _pending[path] = nil
      local bytes
      -- `du` ends with 1 when it could not enter a folder further down, and has the sum of the rest all
      -- the same: that is the size. Killed on the way (a signal) it has none.
      if (result.signal or 0) == 0 then
        local out = result.stdout or ""
        if vim.fn.has("win32") == 1 then
          bytes = tonumber(vim.trim(out))
        else
          local kib = tonumber(out:match("^(%d+)"))
          bytes = kib and (kib * 1024) or nil
        end
      end
      -- No size is an answer as well, kept for as long as one: asked for again with every redraw, the
      -- same folder would start one process after the other.
      cache_set(path, bytes and fmt_bytes(bytes) or "")
      request_render()
      if #Q.list > 0 then schedule_pump(0) end
      item.callback(bytes)
    end)
  )
  if not ok then
    -- the program is not there (no PowerShell, no du): this folder gets no size, the queue goes on
    Q.running = Q.running - 1
    _pending[path] = nil
    vim.notify_once("[filetree] size_info: " .. tostring(err), vim.log.levels.WARN)
    item.callback(nil)
  end
end

---Start the next queued process when the cursor has rested and a slot is free; one per call.
pump = function()
  Q.pump_due = false
  if #Q.list == 0 or Q.running >= M._queue_opts.max_running then return end
  local idle_ms = (uv.hrtime() - Q.last_activity) / 1e6
  if idle_ms < M._queue_opts.quiet_ms then
    return schedule_pump(M._queue_opts.quiet_ms - idle_ms + 1)
  end
  local visible = M._visible_paths()
  local item
  while #Q.list > 0 do
    local next_item = table.remove(Q.list, 1)
    if not next_item.droppable or visible == nil or visible[next_item.key] then
      item = next_item
      break
    end
    -- left the screen before its turn: forgotten, so the row asks again when it comes back
    _pending[next_item.path] = nil
  end
  if not item then return end
  start(item)
  -- the next start waits for the next turn of the loop: a key in between is handled first
  if #Q.list > 0 then schedule_pump(0) end
end

---@param path string
---@param callback fun(bytes: integer|nil)
---@param droppable? boolean  true when a drawn row asks: dropped once the row left the screen
local function query_dir_size(path, callback, droppable)
  if _pending[path] then return end
  _pending[path] = true
  if query_dir_size_helper(path, callback) then return end
  if droppable then M._activity() end
  Q.list[#Q.list + 1] = {
    path = path,
    key = pathutil.slashify(path),
    callback = callback,
    droppable = droppable == true,
  }
  schedule_pump(0)
end

---Forget everything queued (not what already runs).
local function queue_clear()
  for _, item in ipairs(Q.list) do
    _pending[item.path] = nil
  end
  Q.list = {}
end

---@private exposed for TESTS/powershell_quote_spec.lua and TESTS/size_info_queue_spec.lua
M._query_dir_size = query_dir_size

---@private for TESTS/size_info_queue_spec.lua
---@return { queued: integer, running: integer }
function M._queue_state()
  return { queued = #Q.list, running = Q.running }
end

-- ── File size (sync via uv.fs_stat) ──────────────────────────────────────────

local function get_file_size(path)
  local cached = cache_get(path, _cfg.file_ttl_ms)
  if cached then return cached end
  local stat = uv.fs_stat(path)
  if stat then
    local s = fmt_bytes(stat.size)
    cache_set(path, s)
    return s
  end
  return nil
end

-- ── Rendering ─────────────────────────────────────────────────────────────────

---The own tree's decorator for sizes; nil on every other backend.
---@type Filetree.Decorate.Nodes|nil
local _decor = nil
---Paths the tree asked for whose size is not known yet; filled outside the drawing.
---@type table<string, "file"|"directory">
local _wanted = {}
local _filling = false

---Read the sizes the tree asked for and tell it. Never called while a line is drawn.
local function fill_wanted()
  _filling = false
  local wanted = _wanted
  _wanted = {}
  local known = {}
  for path, kind in pairs(wanted) do
    if kind == "file" then
      if get_file_size(path) then known[#known + 1] = path end
    elseif _cfg.dir_async then
      query_dir_size(path, function() end, true)
    end
  end
  if _decor and #known > 0 then _decor.changed(known) end
end

function M._render()
  if not _adapter then return end
  if _decor then
    -- a size that arrived (a folder's, asynchronously): the tree asks again with the next redraw
    _decor.changed()
    return
  end
  local bufnr = _adapter.get_bufnr and _adapter.get_bufnr() or -1
  if bufnr < 0 or not vim.api.nvim_buf_is_valid(bufnr) then return end

  vim.api.nvim_buf_clear_namespace(bufnr, _ns, 0, -1)
  if not _adapter.get_node_at_line then return end

  local line_count = vim.api.nvim_buf_line_count(bufnr)
  for linenr = 0, line_count - 1 do
    local node = _adapter.get_node_at_line(bufnr, linenr)
    if node and node.path then
      local size_str

      if node.type == "file" and _cfg.show_files then
        size_str = get_file_size(node.path)
      elseif node.type == "directory" and _cfg.show_dirs then
        size_str = cache_get(node.path, _cfg.dir_ttl_ms)
        if not size_str and _cfg.dir_async then
          -- Kick off async query; render will be called again when done
          query_dir_size(node.path, function() end, true)
          size_str = "…"
        end
      end

      if size_str and size_str ~= "" then
        pcall(vim.api.nvim_buf_set_extmark, bufnr, _ns, linenr, -1, {
          virt_text = { { " " .. size_str, _cfg.hl_group } },
          virt_text_pos = "eol",
          priority = 40,
        })
      end
    end
  end
end

---Clear the size cache and re-render.
function M.refresh()
  _cache = {}
  queue_clear()
  _pending = {}
  M._render()
end

-- ── Setup ─────────────────────────────────────────────────────────────────────

---@type integer?
local _augroup = nil

---@param config FiletreeSizeInfoConfig
---@param adapter FiletreeAdapter
function M.setup(config, adapter)
  if not config.enabled then return end
  _cfg = vim.tbl_deep_extend("force", vim.deepcopy(DEFAULTS), config)
  _adapter = adapter
  _ns = vim.api.nvim_create_namespace("filetree_size_info")
  if _decor then _decor.remove() end
  _decor = require("filetree.util.decorate").by_node(
    adapter,
    { name = "size", slot = "column", priority = 15 },
    function(node, path)
      local is_dir = node.kind == "dir"
      if (is_dir and not _cfg.show_dirs) or (not is_dir and not _cfg.show_files) then return nil end
      local text = cache_get(path, is_dir and _cfg.dir_ttl_ms or _cfg.file_ttl_ms)
      if text then return { text = text, hl = _cfg.hl_group } end
      -- not known yet: no stat while a line is drawn, it is read right after this redraw
      _wanted[path] = is_dir and "directory" or "file"
      if not _filling then
        _filling = true
        vim.schedule(fill_wanted)
      end
      return nil
    end
  )

  if _augroup then au.del_group(_augroup) end
  _augroup = au.group("filetree_size_info", true)

  if _cfg.autocmds_enabled ~= false then
    bufevents.register("size_info", { "BufEnter:tree", "BufWritePost:*" }, {
      desc = "[filetree] Re-draw the tree's size column; on a write, invalidate that file's cached size first",
      load = function(evt)
        if evt.key:find("BufWritePost", 1, true) == 1 then
          local path = vim.api.nvim_buf_get_name(evt.buf)
          if path ~= "" then cache_invalidate(path) end
        end
        M._render()
      end,
    })

    au.acmd("CursorHold", {
      group = _augroup,
      pattern = "*",
      desc = "[filetree] Refresh the tree's size column while the cursor rests",
      callback = function()
        if bufutil.is_tree_buffer() then M._render() end
      end,
    })

    -- a cursor on the move holds back the next folder process (see "The queue" above)
    au.acmd({ "CursorMoved", "WinScrolled" }, {
      group = _augroup,
      pattern = "*",
      desc = "[filetree] Hold back the next folder-size process while the cursor moves in the tree",
      callback = function()
        if M._queue_state().queued > 0 and bufutil.is_tree_buffer() then M._activity() end
      end,
    })
  end

  M._render()
end

function M.teardown()
  bufevents.unregister("size_info")
  if _decor then _decor.remove() end
  _decor = nil
  _wanted = {}
  queue_clear()
  if _adapter then
    local bufnr = _adapter.get_bufnr and _adapter.get_bufnr() or -1
    if bufnr >= 0 and vim.api.nvim_buf_is_valid(bufnr) then
      vim.api.nvim_buf_clear_namespace(bufnr, _ns, 0, -1)
    end
  end
  _cache = {}
  _adapter = nil
  if _augroup then
    au.del_group(_augroup)
    _augroup = nil
  end
end

return M
