---@module 'filetree.refs.providers.lua'
--- Lua `require()` reference provider.
---
--- Covers `require("foo.bar")`, `require "foo.bar"`, `require('foo.bar')` and
--- anything that wraps them (`pcall(require, "foo.bar")` is just a `require`
--- token followed by a quoted string, so it matches too), also with the string
--- in a line below. A name put together from strings (`"foo." .. "bar"`) is not
--- found: no text search for `foo.bar` leads to it.
---
--- Directory moves cascade: renaming `lua/app/rem/` to `lua/app/remolus/` also
--- rewrites `require("app.rem.sub")` → `require("app.remolus.sub")`. The suffix
--- must start with a literal "." so a same-prefix-different-module
--- (`app.rem_other`) is never touched. `app/rem.lua` beside that folder is
--- what `require("app.rem")` means, and an `init.lua` goes by the name of its
--- folder; slashes (`require("app/rem")`) are kept.
---
--- This is the textual fallback for the language whose server never offers
--- `workspace/willRenameFiles` — lua_ls does not implement it, so without this
--- provider a Lua project silently loses every require() on every move.

local pathutil = require("filetree.refs.pathutil")
-- `relative()` is the display form this repo shows paths in: cwd-relative,
-- home tildified, and always forward-slashed on every OS.
local ftpath = require("filetree.util.path")

local M = {}

M.name = "lua"

---lua_ls never advertises `workspace/fileOperations.willRename`, so a Lua
---project gets no LSP-applied edit to defer to — this provider runs even when
---some other client did handle the rename (see `refs.prefer_lsp`).
M.lsp_exempt = true

---Files that can hold Lua require references.
local EXTENSIONS = { "lua" }

---Absolute `.lua` path → dotted require module name, e.g.
---`".../lua/foo/bar.lua"` → `"foo.bar"`. Mirrors the convention used by
---`paths.lua_require_copy`: a trailing `/init` collapses into its parent.
---
---The leading `.*` is greedy on purpose, so this anchors on the *last*
---`/lua/` segment (the nearest require root) rather than the first — an outer
---ancestor directory that happens to be named `lua` (`~/projects/lua/…`) must
---not be mistaken for it.
---
---`.lua` is stripped when present but not required, so a directory path (a
---renamed directory has no extension at all) resolves too.
---@param abs_path string
---@return string?
function M.module_name(abs_path)
  local rel = pathutil.abs(abs_path):match(".*/lua/(.+)$")
  if not rel then return nil end
  -- pathutil.abs() already strips a trailing slash, but a path that *ends* at
  -- the lua/ root itself would leave `rel` empty rather than "/" — the gsub
  -- below is harmless either way and keeps this independent of that detail.
  rel = rel:gsub("/$", ""):gsub("%.lua$", ""):gsub("/init$", "")
  return (rel:gsub("/", "."))
end

---@internal
---Walk every `require`d module string in `text`, calling `fn(col, module, open)`
---with the 1-based byte column the module name starts at (inside the quotes).
---`open`: something is appended to it (`require("a.b" .. name)`).
---@param text string
---@param fn fun(col: integer, mod: string, open: boolean)
local function each_require(text, fn)
  local pos = 1
  while true do
    local s, e = text:find("require", pos, true)
    if not s then break end
    pos = e + 1

    -- Skip an identifier that merely ends in "require" (my_require) or
    -- continues past it (requires_x).
    local before = s > 1 and text:sub(s - 1, s - 1) or ""
    local after = text:sub(e + 1, e + 1)
    if not before:match("[%w_]") and not after:match("[%w_]") then
      -- optional "(" and whitespace, then the opening quote
      local rest_start = e + 1
      local _, skip_end = text:find("^%s*%(?%s*", rest_start)
      local q_pos = (skip_end or rest_start - 1) + 1
      local quote = text:sub(q_pos, q_pos)
      if quote == '"' or quote == "'" then
        local close = text:find(quote, q_pos + 1, true)
        if close then
          fn(q_pos + 1, text:sub(q_pos + 1, close - 1), text:find("^%s*%.%.", close + 1) ~= nil)
          pos = close + 1
        end
      end
    end
  end
end

---@internal
---The string a line starts with, when a `require(` in the lines above waits for it.
---@param file string
---@param lineno integer
---@param text string
---@return integer|nil col, string|nil mod, boolean|nil open
local function continued(file, lineno, text)
  local lead, quote, mod, rest = text:match("^(%s*)([\"'])(.-)%2(.*)$")
  if not lead or lineno < 2 then return nil end
  local lines = require("filetree.refs.scan").lines_of(file) or {}
  local above = lineno - 1
  while above > 1 and (lines[above] or ""):match("^%s*$") do
    above = above - 1
  end
  local code = (lines[above] or ""):gsub("%-%-.*$", "")
  if not code:find("%f[%w_]require%s*%(?%s*$") and not code:find("%f[%w_]require%s*,%s*$") then
    return nil
  end
  return #lead + #quote + 1, mod, rest:find("^%s*%.%.") ~= nil
end

---@internal
---The module name of `path`, nil when no require() finds it by that: another extension, or a dot in the
---name of a file or folder, which would be read as a separator.
---@param path string
---@param is_dir boolean
---@return string|nil
local function requirable(path, is_dir)
  if not is_dir and not path:match("%.lua$") then return nil end
  local below = pathutil.abs(path):match(".*/lua/(.+)$")
  if not below or (is_dir and below or below:gsub("%.lua$", "")):find(".", 1, true) then
    return nil
  end
  return M.module_name(path)
end

---@param old_path string
---@param ctx FiletreeRefCtx
---@return FiletreeRefPlan|nil
function M.plan(old_path, ctx)
  -- A path outside any `lua/` root has no module name, so nothing can require
  -- it — that is also what keeps this provider off a moved Python package or
  -- an arbitrary directory.
  local old_mod = requirable(old_path, ctx.is_dir)
  if not old_mod then return nil end
  local is_init = not ctx.is_dir and old_path:match("/init%.lua$") ~= nil

  -- foo.lua comes before foo/init.lua
  local beside = false
  if ctx.is_dir or is_init then
    local dir = is_init and ftpath.parent(old_path) or old_path
    beside = vim.uv.fs_stat(dir .. ".lua") ~= nil
  end

  ---@param mod string  with dots
  ---@return boolean
  local function names_it(mod)
    if mod == old_mod then return not beside end
    if ctx.is_dir then return mod:sub(1, #old_mod + 1) == old_mod .. "." end
    return is_init and mod == old_mod .. ".init"
  end

  local needles = { old_mod }
  if old_mod:find(".", 1, true) then needles[2] = (old_mod:gsub("%.", "/")) end

  return {
    needles = needles,
    extensions = EXTENSIONS,

    extract = function(file, lineno, text)
      local refs = {}
      local function found(col, written, open)
        local mod = written:gsub("/", ".")
        if not names_it(mod) or (open and #mod <= #old_mod) then return end
        refs[#refs + 1] = {
          file = file,
          line = lineno,
          col = col,
          text = text,
          target = written,
          provider = M.name,
          source = old_path,
          suffix = written:sub(#old_mod + 1),
          display = string.format("%s:%d: %s", ftpath.relative(file), lineno, vim.trim(text)),
        }
      end
      each_require(text, found)
      -- asked only for a line that has the name in it
      if text:find(needles[1], 1, true) or needles[2] and text:find(needles[2], 1, true) then
        local col, written, open = continued(file, lineno, text)
        if col then found(col, written, open) end
      end
      return refs
    end,

    retarget = function(ref, new_path)
      local new_mod = requirable(new_path, ctx.is_dir)
      if not new_mod then return nil end
      if ref.target:find("/", 1, true) and not ref.target:find(".", 1, true) then
        new_mod = new_mod:gsub("%.", "/")
      end
      -- ".init" goes when the file is no init.lua any more
      if is_init and not new_path:match("/init%.lua$") then return new_mod end
      return new_mod .. (ref.suffix or "")
    end,
  }
end

return M
