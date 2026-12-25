---@module 'filetree.util.path'
--- Pure path operations: normalize, convert, transform, escape.
---
--- No global state, no project-root lookup — every function derives its result
--- purely from its arguments (relative paths resolve against an explicit base or
--- the cwd). Features that need project-root-relative paths pass the base in.

local platform = require("filetree.util.platform")

-- lib.nvim is a hard dependency (see filetree/commands.lua, required
-- unconditionally from filetree/init.lua), so these are plain requires, not
-- presence probes. They stay separate locals (rather than one `require("lib.nvim")`)
-- because each is its own lib.nvim submodule.
local cross_unify = require("lib.nvim.cross.fs.separators.unify_slashes")
local lib_relpath = require("lib.nvim.fs.relpath")
local lib_is_subpath = require("lib.nvim.fs.is_subpath")
local lib_expand_path = require("lib.nvim.cross.fs.expand_path")

local M = {}

---Absolute form of a path that names something real: a node, a buffer name, a line of ripgrep. A `$` or a
---`%` in it is a character of the name, so nothing is expanded; for what a person typed see `M.to_absolute`.
---(`fnamemodify`, not `vim.fs.normalize`, which replaces `$NAME` by the variable of that name.)
---@param p string
---@return string
function M.literal(p)
  return vim.fn.fnamemodify(p, ":p")
end

---The nearest entry called one of `names` in `dir` or a folder above it; in one folder the first name wins.
---(`vim.fs.find` replaces a `$NAME` in the folder it starts from.)
---@param names string[]
---@param dir string  A real, absolute path.
---@param kind string?  Only an entry of this type (`uv.fs_stat`), a link counting as what it leads to.
---@return string?
function M.find_up(names, dir, kind)
  local cur = M.slashify(dir)
  while true do
    for _, name in ipairs(names) do
      local file = vim.fs.joinpath(cur, name)
      local stat = vim.uv.fs_stat(file)
      if stat and (not kind or stat.type == kind) then return file end
    end
    local up = vim.fs.dirname(cur)
    if not up or up == cur then return nil end
    cur = up
  end
end

---The entries of the folder `dir` as `name, type`; none when it cannot be read.
---(`vim.fs.dir` replaces a `$NAME` in the path.)
---@param dir string  A real path.
---@return fun(): string?, string?
function M.entries(dir)
  local handle = vim.uv.fs_scandir(dir)
  return function()
    if not handle then return nil end
    return vim.uv.fs_scandir_next(handle)
  end
end

---The path a person left in a prompt that was filled in with a file in `dir`: `$NAME` and `~` are expanded,
---once, in what they typed. `dir` is a real folder and stays as it is while it still stands in front.
---@param input string
---@param dir string  Forward slashes, no trailing one.
---@return string  Forward slashes.
function M.from_prompt(input, dir)
  input = M.slashify(input)
  local rest = input:sub(#dir + 1)
  if input:sub(1, #dir) == dir and rest:sub(1, 1) == "/" then
    input = dir .. lib_expand_path(rest)
  else
    input = lib_expand_path(input)
  end
  return vim.fs.normalize(input, { expand_env = false })
end

---Expand env references, resolve to absolute path and strip surrounding quotes. For text a person typed or
---configured; a path that names something real goes through `M.literal`.
---
---Deliberately not `vim.fn.expand` (SEC-34): `p` here can be a raw path typed
---by the user or read from a config value, and vim.fn.expand runs a backtick
---span through `&shell` and treats `%`/`#`/`<cfile>`/`<cword>` as command-line
---specials, none of which belong on arbitrary path text.
---`lib.nvim.cross.fs.expand_path` is a pure string expansion (no shellout), so
---this is safe.
---@param p string
---@return string
function M.to_absolute(p)
  p = lib_expand_path(p)
  p = vim.fn.fnamemodify(p, ":p")
  return (p:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1"))
end

---Expand to absolute path and normalize separators to the OS default.
---Kept as an alias of to_absolute for backwards compatibility.
---@param p string
---@return string
function M.normalize(p)
  return M.to_absolute(p)
end

---Convert a real path (see `M.literal`) to a Unix-style absolute one (forward slashes).
---@param p string
---@return string
function M.to_unix(p)
  return (M.literal(p):gsub("\\", "/"))
end

---Replace backslashes with forward slashes, without touching absoluteness or
---the path's meaning otherwise (no fnamemodify, no cwd resolution) — a pure
---string transform. This is filetree's single canonical separator: prompts,
---notifications and any other path shown to the user always display with `/`,
---on every OS, and any raw path typed by the user (who may type either `/` or
---`\`) is sanitized to this form immediately after `vim.ui.input` returns, before
---it is used for anything. Forward slashes work fine for Neovim's own path/buffer
---APIs and for libuv on Windows; only literal OS-shell invocations (e.g.
---explorer.exe, cmd /c) need native backslashes, and those call sites convert
---explicitly at the point of use (see open_in_fm/open_with).
---@param p string
---@return string
function M.slashify(p)
  return cross_unify(p)
end

---Convert a real path (see `M.literal`) to a Windows-style absolute one (backslashes).
---@param p string
---@return string
function M.to_win(p)
  return (M.literal(p):gsub("/", "\\"))
end

---Return the parent directory of a path (forward-slash, see M.slashify).
---@param p string
---@return string
function M.parent(p)
  return M.slashify(vim.fn.fnamemodify(p, ":h"))
end

---Whether `p` is `root` or lies below it: "is this file of the project the tree shows".
---
---As spelled first: a file in a linked folder of the tree is in the tree, wherever the link leads. Then with
---both sides resolved (the `{}` makes is_subpath go through `lib.nvim.fs.normkey`): `p` comes from a buffer
---name and `root` from a tree plugin, so on Windows they can differ in drive-letter case or in 8.3 short
---form, and elsewhere in a link above the root.
---@param p string
---@param root string
---@return boolean
function M.is_under(p, root)
  local q, r = M.slashify(p), M.slashify(root)
  if lib_is_subpath(q, r, { realpath = false }) then return true end
  local ok, under = pcall(lib_is_subpath, q, r, {})
  return ok and under or false
end

---Is `p` a path of this disk, absolute: one whose folder may be looked at? Not a share (that can take seconds, or send
---the login), not `term://...`.
---@param p string  Forward slashes.
---@return boolean
local function on_disk(p)
  return p:sub(1, 2) ~= "//" and (p:sub(1, 1) == "/" or p:match("^%a:/") ~= nil)
end

---@param p string
---@return string
local function fold(p)
  return platform.is_windows() and vim.fn.tolower(p) or p
end

---The folder `dir` with every link in it resolved, and a slash at its end.
---@param dir string  Forward slashes.
---@param seen table<string, string>  What was resolved before: a list of files names the same few folders.
---@return string
local function resolved(dir, seen)
  local real = seen[dir]
  if not real then
    real = require("lib.nvim.fs.normkey")(dir):gsub("/+$", "") .. "/"
    seen[dir] = real
  end
  return real
end

---@type table<string, string>?
local _seen = nil

---What was resolved in this turn of the event loop, for the rows of one list or the files of one search.
---@return table<string, string>
local function this_turn()
  if not _seen then
    _seen = {}
    vim.schedule(function()
      _seen = nil
    end)
  end
  return _seen
end

---The directory entry `p` stands for: its folder resolved, the entry itself not. A link is an entry of its own, not
---the file it leads to, and a file that is gone by now still has its folder. A share stays as it is spelled.
---@param p string
---@param seen? table<string, string>  One table for the calls of one comparison; default: that of this turn of the
---  event loop, for many calls in a row.
---@return string key  Forward slashes; for comparing only (lower case on Windows).
---@return string entry  The same path, its case kept.
function M.entry_key(p, seen)
  local q = M.slashify(p)
  local dir, name = q:match("^(.*/)([^/]+)/*$")
  local entry = dir and on_disk(q) and resolved(dir, seen or this_turn()) .. name or q
  return fold(entry), entry
end

---The folders `in_root(p, root)` looks at on the disk: none when `p` is spelled below `root`.
---@param p string  Absolute path.
---@param root string
---@return string[]
function M.in_root_asks(p, root)
  local q, r = M.slashify(p), (M.slashify(root):gsub("/+$", ""))
  if q == r or q:sub(1, #r + 1) == r .. "/" then return {} end
  local dir = q:match("^(.*/)[^/]+/*$")
  if not dir or not on_disk(q) or not on_disk(r .. "/") then return {} end
  return { dir, r .. "/" }
end

---`p` as a tree rooted at `root` spells it. Neovim resolves the folder in the name of a buffer, a tree shows its files
---below the root it was given: with a linked folder on the way (`/tmp` on macOS) the two never compare equal. A path
---that is spelled below `root`, or that does not lie below it at all, comes back untouched.
---@param p string  Absolute path.
---@param root string
---@return string
function M.in_root(p, root)
  local asks = M.in_root_asks(p, root)
  if #asks == 0 then return p end
  local r, name = M.slashify(root):gsub("/+$", ""), M.slashify(p):match("([^/]+)/*$")
  local seen = this_turn()
  local below, top = resolved(asks[1], seen), resolved(asks[2], seen)
  if fold(below:sub(1, #top)) ~= fold(top) then return p end
  return r .. "/" .. below:sub(#top + 1) .. name
end

---Return the filename (tail) of a path.
---@param p string
---@return string
function M.basename(p)
  return vim.fn.fnamemodify(p, ":t")
end

---Resolve a path to a directory: a file yields its parent, a directory yields
---itself. Used to turn a node path into a working directory.
---@param p string
---@return string
function M.ensure_dir(p)
  if p == nil or p == "" then return platform.get_cwd() end
  if vim.fn.isdirectory(p) == 1 then return p end
  local parent = M.parent(p)
  if parent == "" or parent == "." then return platform.get_cwd() end
  return parent
end

---The leading part of `p` that names the cwd, or nil when `p` is not under it.
---
---`getcwd()` reports the physical directory while a node keeps the spelling the tree was rooted
---with, so `/tmp/x` and a cwd of `/private/tmp/x` (macOS), or any project reached through a symlink,
---do not share a prefix although the one is inside the other. A plain prefix check is tried first;
---only a path that fails it pays for the `fs_realpath` walk up its ancestors. Forward slashes.
---@param p string  Absolute path.
---@return string?
function M.cwd_alias(p)
  local q = M.slashify(p)
  -- A relative path would climb to `.`, which resolves to the cwd: it names no alias.
  if not (q:sub(1, 1) == "/" or q:match("^%a:/")) then return nil end
  local cwd = vim.fn.getcwd()
  local slashed_cwd = M.slashify(cwd):gsub("/+$", "")
  if q == slashed_cwd or q:sub(1, #slashed_cwd + 1) == slashed_cwd .. "/" then
    return slashed_cwd
  end

  local uv = vim.uv or vim.loop
  local real_cwd = uv.fs_realpath(cwd)
  if not real_cwd then return nil end
  local function canon(real)
    real = M.slashify(real)
    return platform.is_windows() and real:lower() or real
  end
  real_cwd = canon(real_cwd)

  local dir = q:gsub("/+$", "")
  while dir ~= "" do
    local real = uv.fs_realpath(dir)
    if real and canon(real) == real_cwd then return dir end
    local parent = vim.fs.dirname(dir)
    if not parent or parent == dir then return nil end
    dir = parent
  end
  return nil
end

---`p` with a symlinked spelling of the cwd replaced by the cwd itself, so that `fnamemodify(":.")`
---can strip it; every other path comes back untouched. See `M.cwd_alias`.
---@param p string  Absolute path.
---@return string
function M.in_cwd(p)
  local alias = M.cwd_alias(p)
  if not alias then return p end
  local cwd = M.slashify(vim.fn.getcwd()):gsub("/+$", "")
  if alias == cwd then return p end
  return cwd .. M.slashify(p):sub(#alias + 1)
end

---Return `p` relative to `base` (default: cwd). Falls back to `:~:.` form when
---`p` is not under `base`. Purely argument-driven — no project-root lookup.
---@param p    string
---@param base string?  Base directory (default: cwd).
---@return string
function M.relative(p, base)
  base = base or platform.get_cwd()
  local abs_p = M.to_unix(p):gsub("/$", "")
  local abs_base = M.to_unix(base):gsub("/$", "")

  -- Descendant check happens locally first (not by inspecting lib.nvim's
  -- return value) so this stays correct regardless of what lib.nvim.fs.relpath
  -- does for the non-descendant case — it only gets called for the exact case
  -- both algorithms are known to agree on.
  if abs_p:sub(1, #abs_base) == abs_base then return lib_relpath(abs_p, abs_base) end
  -- The same with a linked folder on the way: `getcwd()` is resolved, a node is not.
  local here = M.in_root(abs_p, abs_base)
  if here ~= abs_p then return lib_relpath(here, abs_base) end

  -- Not under base: fall back to fnamemodify's ":~:.", which additionally
  -- tildifies the home directory — a UX nicety this plugin's display
  -- convention wants that lib.nvim.fs.relpath doesn't do. slashify keeps the
  -- result consistent with the forward-slash convention.
  return M.slashify(vim.fn.fnamemodify(abs_p, ":~:."))
end

---Return `p` relative to `base` in the form a Markdown link target needs:
---`./x/y` for a descendant, `../x/y` for anything else under a shared root.
---
---This is deliberately not `M.relative`. That one answers "how do I *show* this
---path" and falls back to a `~`-tildified `:~:.` form for a non-descendant,
---which is unusable as a link target; this one answers "what do I *write* into
---a file living in `base`", so it climbs out with `..` and marks a descendant
---with an explicit `./` — a bare `docs/X.md` resolves against the reader's cwd
---in some renderers, `./docs/X.md` never does.
---
---Returns the absolute path unchanged when the two share no root at all
---(different Windows drive letters) — there is no relative form then.
---@param p    string
---@param base string  Base *directory* (for a file, pass its parent).
---@return string
function M.dot_relative(p, base)
  local abs_p = M.to_unix(p):gsub("/+$", "")
  local abs_base = M.to_unix(base):gsub("/+$", "")

  local rel = lib_relpath(abs_p, abs_base)

  -- An absolute result is the "no relative form exists" case; leave it be.
  if rel:match("^%a:/") or rel:sub(1, 1) == "/" then return rel end
  if rel == "." or rel == ".." then return rel end
  if rel:match("^%.%.?/") then return rel end
  return "./" .. rel
end

---Escape a path for use as a vim command argument.
---@param p string
---@return string
function M.fnameescape(p)
  return vim.fn.fnameescape(p)
end

---Escape a path as a single shell argument (cross-platform quoting).
---@param p string
---@return string
function M.escape_shell_arg(p)
  if platform.is_windows() then return '"' .. p:gsub('"', '""') .. '"' end
  return "'" .. p:gsub("'", "'\\''") .. "'"
end

---Wrap a path in double quotes only when it contains whitespace.
---@param p string
---@return string
function M.quote_if_needed(p)
  if p:find("%s") then return '"' .. p .. '"' end
  return p
end

return M
