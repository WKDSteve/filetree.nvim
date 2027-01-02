---@module 'filetree.refs.report'
--- On-demand reports over the reference engine, the read-only counterpart of
--- the rewrite-on-mutation pipeline:
---
---   :Filetree references [path]      who points at this file -- a popup (or a
---                                    picker) of every site, <CR> jumps there
---   :Filetree refs unused [dir]      which files under a folder nobody points
---                                    at, with a pick-and-trash step
---
--- Counting itself lives in `filetree.refs.usage`; this module resolves the
--- target, picks the view and does the jump.

local usage = require("filetree.refs.usage")
local assets = require("filetree.refs.assets")
local scan = require("filetree.refs.scan")
local pathutil = require("filetree.refs.pathutil")
local ftfs = require("filetree.util.fs")
local ftpath = require("filetree.util.path")
local buffer = require("filetree.util.buffer")
local window = require("filetree.util.window")
local settled = require("filetree.refs.settled")
local delete_scope = require("filetree.refs.delete_scope")
local ui_select = require("filetree.util.select")
local refs_picker = require("filetree.util.refs_picker")
local notify = require("filetree.util.notify").create("[filetree.refs]")

local M = {}

-- Longest source line shown in the popup before it is cut (the full line is
-- one jump away; the popup only has to identify the site).
local MAX_TEXT = 90

---@internal
---@return FiletreeAdapter?
local function adapter()
  local ok, main = pcall(require, "filetree")
  if not ok then return nil end
  return main.adapter()
end

---The path a report should be about: an explicit argument, else the node
---under the cursor (when run from the tree), else the focused editor buffer.
---@param arg string?
---@return string? path  Absolute, forward slashes.
function M.resolve_target(arg)
  -- to_absolute resolves "~" and "$VAR", once; nothing else in the argument is special
  if arg and arg ~= "" then
    local target = ftpath.slashify(ftpath.to_absolute(arg))
    -- a folder comes back with a slash at its end: joined with a name it is "dir//name", no buffer has that name
    return (target:gsub("([^:])/+$", "%1"))
  end
  local ad = adapter()
  if ad and buffer.is_tree_buffer() then
    local node = ad.get_current_node()
    if node and node.path then return ftpath.slashify(node.path) end
  end
  local ctx = buffer.context()
  return ctx and ftpath.slashify(ctx.file) or nil
end

---@internal
---"3 References" / "1 Reference".
---@param n integer
---@return string
local function noun(n)
  return string.format("%d Reference%s", n, n == 1 and "" or "s")
end

---Where a report was asked for. The count and the list take their time, and
---another window may be entered meanwhile.
---@class FiletreeRefsAsked
---@field win integer
---@field buf integer
---@field editor? integer      the window a file opens in: this one, or from the tree the one beside it
---@field editor_buf? integer  what that showed

---@internal
---@return FiletreeRefsAsked
local function asked_here()
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  local editor = win ---@type integer?
  if
    buffer.is_tree_buffer()
    or vim.bo[buf].buftype ~= ""
    or vim.api.nvim_win_get_config(win).relative ~= ""
  then
    local ad = adapter()
    editor = buffer.find_editor_win(ad and ad.get_winid and ad.get_winid() or nil)
  end
  return {
    win = win,
    buf = buf,
    editor = editor,
    editor_buf = editor and vim.api.nvim_win_get_buf(editor) or nil,
  }
end

---Open the file of `ref` at its line, in an editor window (never in the tree
---window).
---@param ref FiletreeRef
---@param asked? FiletreeRefsAsked  Open it in the window it was asked for in. When that is closed or shows another
---  buffer, nothing is replaced and the place is named.
function M.jump(ref, asked)
  local ad = adapter()
  local win
  if asked and asked.editor then
    local editor = asked.editor --[[@as integer]]
    win = editor
    if
      not vim.api.nvim_win_is_valid(editor)
      or vim.api.nvim_win_get_buf(editor) ~= asked.editor_buf
    then
      notify.warn(
        ("not opened, the window it was asked in is closed or shows another buffer: %s:%d"):format(
          ref.file,
          ref.line
        )
      )
      return
    end
  elseif not asked then
    win = buffer.find_editor_win(ad and ad.get_winid and ad.get_winid() or nil)
  end
  if not win then win = window.open_editor_window(ad) end
  if win and vim.api.nvim_win_is_valid(win) then vim.api.nvim_set_current_win(win) end
  local ok, err = pcall(require("filetree.util.open_literal").open, ref.file)
  if not ok then
    notify.warn("could not open " .. ref.file .. ": " .. tostring(err))
    return
  end
  pcall(vim.api.nvim_win_set_cursor, 0, { ref.line, math.max((ref.col or 1) - 1, 0) })
  pcall(vim.cmd.normal, { "zz", bang = true })
end

---@internal
---@param ref FiletreeRef
---@param root string
---@return string
local function popup_line(ref, root)
  local text = vim.trim(ref.text or "")
  if vim.fn.strchars(text) > MAX_TEXT then
    text = vim.fn.strcharpart(text, 0, MAX_TEXT - 1) .. "…"
  end
  return string.format("%s:%d  %s", ftpath.relative(ref.file, root), ref.line, text)
end

---Show the sites of `u` for `target` in the configured view.
---@param target string
---@param u FiletreeRefUsage
---@param opts? { view?: "popup"|"picker", asked?: FiletreeRefsAsked }  `asked`: default here
function M.present(target, u, opts)
  local asked = opts and opts.asked or asked_here()
  local cfg = require("filetree.refs").config()
  local view = (opts and opts.view) or (cfg.report and cfg.report.view) or "popup"
  local title = string.format("%s: %s", noun(u.count), ftpath.basename(target))

  if view == "picker" then
    refs_picker.browse(u.refs, { prefer = cfg.picker, title = title })
    return
  end

  local root = require("filetree.refs").resolve_root(target)
  ui_select(u.refs, {
    prompt = title,
    relative = "editor",
    format_item = function(ref)
      return popup_line(ref, root)
    end,
  }, function(ref)
    if ref then M.jump(ref, asked) end
  end)
end

---`:Filetree references [path]` -- count the references to one file and show
---where they are.
---@param arg string?
---@param opts? { view?: "popup"|"picker" }
function M.references(arg, opts)
  local target = M.resolve_target(arg)
  if not target then
    notify.warn("Nothing to check: not on a tree node, no file buffer focused, and no path given")
    return
  end
  if vim.fn.isdirectory(target) == 1 then return M.unused(nil, { dirs = { target } }) end
  if vim.uv.fs_stat(target) == nil then
    notify.warn("no such file: " .. ftpath.relative(target))
    return
  end

  local asked = asked_here()
  -- the list takes the focus: only from who still waits for it
  local function still_here()
    return vim.api.nvim_get_current_win() == asked.win
      and vim.api.nvim_get_current_buf() == asked.buf
      and vim.api.nvim_get_mode().mode:sub(1, 1) == "n"
  end

  local function count(known)
    local root = require("filetree.refs").resolve_root(target)
    if not known then
      notify.warn("The project root is not known, searching only " .. ftpath.relative(root))
    end
    usage.count({ target }, { root = root }, function(by_path, meta)
      local u = by_path[target]
      if meta.incomplete and not meta.cancelled then
        notify.warn("References may be missing: " .. usage.blind_reason(meta))
      end
      if not u or u.count == 0 then
        notify.info(
          string.format(
            "0 references to %s (%s)",
            ftpath.relative(target),
            #meta.providers > 0 and table.concat(meta.providers, ", ") .. " scanned"
              or "no provider is enabled"
          )
        )
        return
      end
      if not still_here() then
        notify.info(
          ("%s to %s, not listed since you moved on"):format(noun(u.count), ftpath.relative(target))
        )
        return
      end
      M.present(target, u, vim.tbl_extend("force", opts or {}, { asked = asked }))
    end)
  end
  settled.run(
    { target },
    count,
    "A folder of this project answers slowly: the references are counted once it is known"
  )
end

-- ── Unused files ──────────────────────────────────────────────────────────────

-- Files one `refs unused` sweep will count at most; past it the list is cut
-- (and says so) rather than the editor churning through a whole monorepo.
local DEFAULT_MAX_FILES = 5000

---@internal
---@param bytes integer
---@return string
local function human_size(bytes)
  if bytes < 1024 then return string.format("%d B", bytes) end
  if bytes < 1024 * 1024 then return string.format("%.0f KB", bytes / 1024) end
  return string.format("%.1f MB", bytes / 1024 / 1024)
end

---@internal
---The directory the caller points at: the argument, else the node under the cursor (its own
---directory, or a file's parent). nil: neither, the configured asset roots are meant.
---@param arg string?
---@return string[]?
local function named_dirs(arg)
  if arg and arg ~= "" then
    local target = M.resolve_target(arg)
    return target and { target } or {}
  end

  local ad = adapter()
  if ad and buffer.is_tree_buffer() then
    local node = ad.get_current_node()
    if node and node.path then
      local node_path = ftpath.slashify(node.path)
      return { vim.fn.isdirectory(node_path) == 1 and node_path or ftpath.parent(node_path) }
    end
  end
end

---@internal
---The configured asset roots under the project root of `cwd` (which may be `cwd` itself), those
---that are there, and that root: what they hold is judged under it, not under the root of the first
---folder, which a marker in between would narrow. Asks for it: call it once it is certain.
---@param cwd string
---@return string[] dirs
---@return string root
local function asset_dirs(cwd)
  local refs = require("filetree.refs")
  local cfg = refs.config()
  local roots = (cfg.outgoing_assets and cfg.outgoing_assets.roots) or assets.DEFAULT_ROOTS
  local root = refs.resolve_dir_root(cwd)
  local base = (root:gsub("/+$", ""))
  local dirs = {}
  for _, r in ipairs(roots) do
    local dir = ftpath.slashify(base .. "/" .. r)
    if vim.fn.isdirectory(dir) == 1 then dirs[#dirs + 1] = dir end
  end
  return dirs, root
end

---@internal
---Run `go` once the search root of `path` is certain. Under the stand-in of a slow folder, files
---that the rest of the project references would show as unused: when the root stays unknown, this
---says so and nothing is offered.
---@param path string
---@param go fun()
---@param is_dir boolean?  `path` is a folder asked about itself, searched from there
local function once_root_known(path, go, is_dir)
  local run = is_dir and settled.run_dirs or settled.run
  run({ path }, function(known)
    if not known then
      return notify.warn(
        "A folder does not answer: nothing is offered for deletion. Try again later"
      )
    end
    go()
  end, "A folder of this project answers slowly: unused files are listed once it is known")
end

---@internal
---Every file under `dirs` that passes the extension filter, capped.
---@param dirs string[]
---@param extensions string[]?  nil = every file
---@param max_files integer
---@return string[] files, boolean truncated, integer total
local function collect_files(dirs, extensions, max_files)
  local wanted
  if extensions then
    wanted = {}
    for _, e in ipairs(extensions) do
      wanted[e:lower()] = true
    end
  end

  local files, seen = {}, {}
  for _, dir in ipairs(dirs) do
    local found = ftfs.collect_recursive(dir, "files", function(name)
      return scan.PRUNE_DIRS[name] == true
    end)
    for _, f in ipairs(found) do
      local file = ftpath.slashify(f)
      local ext = file:match("%.([%w_]+)$")
      if not seen[file] and (not wanted or (ext and wanted[ext:lower()])) then
        seen[file] = true
        files[#files + 1] = file
      end
    end
  end
  table.sort(files)

  local total = #files
  if total > max_files then
    for i = total, max_files + 1, -1 do
      files[i] = nil
    end
  end
  return files, total > max_files, total
end

---@internal
---Whether `dir` lies under `root` once both are resolved on disk. A lexical
---compare alone refuses an 8.3 short-name spelling of an in-project folder
---and accepts a junction/symlink inside the project that leads elsewhere
---(which the search does not follow). Falls back to the lexical answer for a
---path that cannot be resolved.
---@param dir string
---@param root string
---@return boolean
local function contained(dir, root)
  local uv = vim.uv or vim.loop
  local real_dir, real_root = uv.fs_realpath(dir), uv.fs_realpath(root)
  if real_dir and real_root then return pathutil.under(real_dir, real_root) end
  return pathutil.under(dir, root)
end

---Move `paths` to the trash through the trash feature (its confirmation,
---undo history and buffer cleanup apply). Replaceable so a caller or test can
---intercept it.
---@param paths string[]
function M.delete_paths(paths)
  local ok, main = pcall(require, "filetree")
  local trash = ok and main.feature and main.feature("trash") or nil
  if not trash or type(trash.delete_current) ~= "function" then
    notify.warn("the trash feature is not enabled -- nothing was deleted")
    return
  end
  trash.delete_current({ paths = paths })
end

---@internal
---What lies at `path`, links not followed, to be compared later.
---@param path string
---@return { type: string, dev: integer, ino: integer, size: integer, mtime: table }?
local function identity(path)
  local stat = vim.uv.fs_lstat(path)
  return stat
    and {
      type = stat.type,
      dev = stat.dev,
      ino = stat.ino,
      size = stat.size,
      mtime = stat.mtime,
    }
end

---@internal
---Hand to the trash what was chosen from the list of unused files. The last check before it, whatever picker the
---choice came from and whether or not the trash feature asks: only files of that list, only as they were when it was
---made, and only those that nothing references now either.
---@param chosen table[]  Entries of the picker
---@param shown table<string, table>  file of the list → its `identity` at that time
---@param root string  The nearest project of the list, for the names shown
---@param roots string[]  The search roots the list was made with
local function trash_chosen(chosen, shown, root, roots)
  local left_out = {}
  ---@param file string?
  ---@param why string
  local function leave(file, why)
    left_out[#left_out + 1] = ("%s (%s)"):format(file and ftpath.relative(file, root) or "?", why)
  end
  local function report_left_out()
    if #left_out == 0 then return end
    notify.warn("Not sent to the trash: " .. table.concat(left_out, ", "))
  end

  local files, seen = {}, {}
  for _, entry in ipairs(chosen) do
    local file = entry.file
    if not file or not shown[file] then
      leave(file, "not in the list")
    elseif not seen[file] then
      seen[file] = true
      files[#files + 1] = file
    end
  end
  if #files == 0 then return report_left_out() end

  -- the list may have been open for as long as it likes
  usage.count_all(files, roots, function(by_path, meta)
    if meta.cancelled or meta.incomplete or #meta.providers == 0 then
      local why = meta.incomplete and not meta.cancelled and (": " .. usage.blind_reason(meta))
        or ""
      notify.warn(
        "Could not check again whether the files are still unused -- nothing was deleted" .. why
      )
      return
    end
    local paths = {}
    for _, file in ipairs(files) do
      local now = identity(file)
      if not now then
        leave(file, "no longer there")
      elseif not vim.deep_equal(now, shown[file]) then
        leave(file, "changed since it was listed")
      elseif by_path[file].count > 0 then
        leave(file, "referenced by now")
      else
        paths[#paths + 1] = file
      end
    end
    report_left_out()
    if #paths > 0 then M.delete_paths(paths) end
  end)
end

---@internal
---The files under `dirs` that nothing references, offered for the trash. Call it once the search
---root of `dirs[1]` is certain.
---@param dirs string[]
---@param all boolean?
---@param root string  The nearest project of the folders.
local function list_unused(dirs, all, root)
  local refs = require("filetree.refs")
  local cfg = refs.config()
  local report_cfg = cfg.report or {}

  local extensions
  if not all then
    extensions = report_cfg.extensions
      or (cfg.outgoing_assets and cfg.outgoing_assets.extensions)
      or assets.DEFAULT_EXTENSIONS
  end
  local files, truncated, total =
    collect_files(dirs, extensions, report_cfg.max_files or DEFAULT_MAX_FILES)
  local where = ftpath.relative(dirs[1]) .. (#dirs > 1 and string.format(" (+%d)", #dirs - 1) or "")
  if #files == 0 then
    notify.info("No candidate files in " .. where)
    return
  end
  if truncated then
    notify.warn(
      string.format(
        "%d files in %s -- only the first %d are checked (refs.report.max_files)",
        total,
        where,
        #files
      )
    )
  end

  ---@param chain string[]  The marked folders above the files (see `delete_scope`).
  local function count(chain)
    -- The search only looks under the root. A folder outside it (no project
    -- marker, `scan.root = "cwd"`, a tree node elsewhere) would show every file
    -- as unreferenced -- refuse instead of offering them for deletion.
    -- searched: the widest project first, then every package on the way down to the files, those below
    -- the folder that was asked about too
    local roots = { root }
    for _, dir in ipairs(chain) do
      if not vim.tbl_contains(roots, dir) then roots[#roots + 1] = dir end
    end
    table.sort(roots, function(a, b)
      return #a < #b
    end)
    local widest = delete_scope.outermost(dirs[1], roots) or root
    for _, dir in ipairs(dirs) do
      if not contained(dir, widest) then
        notify.warn(
          string.format(
            "%s is outside the search root %s -- references there would be missed; "
              .. "nothing is offered for deletion (open it from inside the project, or set refs.scan.root)",
            ftpath.relative(dir),
            widest
          )
        )
        return
      end
    end
    usage.count_all(files, roots, function(by_path, meta)
      -- A partial or blind sweep would call referenced files unused -- never
      -- offer those for deletion.
      if meta.cancelled or meta.incomplete then
        notify.warn(
          meta.cancelled and "Cancelled -- no result, nothing is offered for deletion"
            or "The search could not see everything -- nothing is offered for deletion: "
              .. usage.blind_reason(meta)
              .. " (searched "
              .. widest
              .. ")"
        )
        return
      end
      if #meta.providers == 0 then
        notify.warn(
          "No reference provider is enabled (refs.providers) -- cannot tell what is unused"
        )
        return
      end

      -- nothing marks a project: a file one level up may use what looks unused here
      if delete_scope.unprojected(dirs, chain) then
        notify.warn("Nothing is offered for deletion: " .. delete_scope.no_project_text(widest))
        return
      end

      local entries, shown = {}, {}
      for _, f in ipairs(files) do
        if by_path[f] and by_path[f].count == 0 then
          shown[f] = identity(f)
          local stat = vim.uv.fs_stat(f)
          local rel = ftpath.relative(f, root)
          entries[#entries + 1] = {
            file = f,
            line = 1,
            col = 1,
            display = rel,
            label = string.format("%s  (%s)", rel, human_size(stat and stat.size or 0)),
          }
        end
      end

      local unread = scan.unread_note(widest)
      notify.info(
        string.format(
          "%d of %d file(s) unused in %s  [scanned: %s]%s",
          #entries,
          #files,
          where,
          table.concat(meta.providers, ", "),
          unread and ("  " .. unread) or ""
        )
      )
      if #entries == 0 then return end

      refs_picker.pick(entries, {
        prefer = cfg.picker,
        title = string.format("%d unused: %s", #entries, where),
        qf_hint = "Unused files in the quickfix list. Delete lines (e.g. `dd`) for files you "
          .. "want to KEEP, then run `:Filetree mdrefs confirm` to move the rest to the trash.",
      }, function(selected)
        trash_chosen(selected, shown, root, roots)
      end, function() end)
    end)
  end

  local folders, seen = vim.list_extend({}, dirs), {}
  for _, file in ipairs(files) do
    local parent = ftpath.parent(file)
    if not seen[parent] then
      seen[parent] = true
      folders[#folders + 1] = parent
    end
  end
  delete_scope.run(folders, function(chain)
    if not chain then
      return notify.warn(
        "A folder does not answer: nothing is offered for deletion. Try again later"
      )
    end
    count(chain)
  end, "A folder of this project answers slowly: unused files are listed once it is known")
end

---@internal
---Drop what is no folder and go on to the files once the search root is certain.
---@param dirs string[]
---@param all boolean?
---@param root string?  Search root; default the one of `dirs[1]`
local function sweep(dirs, all, root)
  for i = #dirs, 1, -1 do
    if vim.fn.isdirectory(dirs[i]) ~= 1 then
      notify.warn(
        "not a directory: " .. ftpath.relative(dirs[i]) .. " -- see `:Filetree references`"
      )
      table.remove(dirs, i)
    end
  end
  if #dirs == 0 then
    notify.warn("No directory to check: give one, or put the cursor on a tree node")
    return
  end

  -- the folder's own root, a marker in it counts: from its parent, a repository that was asked about
  -- would be searched from whatever lies around it
  once_root_known(dirs[1], function()
    list_unused(dirs, all, root or require("filetree.refs").resolve_dir_root(dirs[1]))
  end, true)
end

---`:Filetree refs unused [dir] [--all] [--picker|--popup]` -- list the files
---under a folder that no scanned file references, and offer to trash a
---selection of them.
---
---By default only asset-like files are considered (`refs.report.extensions`,
---else the asset allowlist of `filetree.refs.assets`); `--all` lifts that.
---A file referenced only from a kind of file no enabled provider can read
---shows up as unused -- the summary names the providers that did run.
---@param arg string?  Directory; default the node under the cursor, else the asset roots.
---@param opts? { all?: boolean, dirs?: string[] }  `dirs`: the folders themselves, already resolved
function M.unused(arg, opts)
  opts = opts or {}
  local dirs = opts.dirs or named_dirs(arg)
  if dirs then return sweep(dirs, opts.all) end

  -- kept: the folder that was asked about, whatever the cwd is by the time the root is known
  local cwd = vim.fn.getcwd()
  once_root_known(cwd, function()
    local asset_roots, root = asset_dirs(cwd)
    sweep(asset_roots, opts.all, root)
  end, true)
end

return M
