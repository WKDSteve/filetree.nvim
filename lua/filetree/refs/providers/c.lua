---@module 'filetree.refs.providers.c'
--- `#include` lines of C and C++ (`#import` and `#include_next` too).
---
--- `#include "x.h"` starts at the folder of the file, then like `<x.h>` at the
--- include folders of the build. Those are not known here; taken for one are the
--- project root, every folder above the including file, and a folder named
--- `include`, `inc`, `src`, `source` or `lib` below the root.
---
--- A moved header keeps the way it was written: from the same include folder when
--- it still lies in it, from another one it lies in, else relative to the file.
--- `<x.h>` never becomes a relative path.

local ftpath = require("filetree.util.path")
local pathutil = require("filetree.refs.pathutil")

local M = {}

M.name = "c"
-- clangd does not rewrite includes when a file is renamed
M.lsp_exempt = true

-- stylua: ignore
M.extensions = {
  "c", "cc", "cpp", "cxx", "c++", "h", "hh", "hpp", "hxx", "h++", "inl", "inc", "ipp", "tpp", "txx",
  "ixx", "cppm", "m", "mm", "cu", "cuh",
}

local INCLUDE_DIRS = { include = true, inc = true, src = true, source = true, lib = true }

---@internal
---The path of an include line.
---@param text string
---@return integer|nil col, string|nil path, boolean|nil quoted
local function include_of(text)
  local lead, word, open, path, close = text:match('^(%s*#%s*([%a_]+)%s*)(["<])([^">]+)([">])')
  if not lead or (open == '"') ~= (close == '"') then return nil end
  if word ~= "include" and word ~= "import" and word ~= "include_next" then return nil end
  if path:find("\\", 1, true) or path:match("^/") or path:match("^%a:") then return nil end
  return #lead + 2, path, open == '"'
end

---@internal
---@param path string
---@return boolean
local function on_disk(path)
  return vim.uv.fs_stat(path) ~= nil
end

---@internal
---Whether an include path may start at `dir`.
---@param dir string
---@param file string  the including one
---@param root string
---@return boolean
local function starts_at(dir, file, root)
  if pathutil.same(dir, root) or pathutil.under(file, dir) then return true end
  return pathutil.under(dir, root) and INCLUDE_DIRS[ftpath.basename(dir):lower()] == true
end

---@internal
---`path` as written from the include folder closest to it.
---@param path string
---@param root string
---@return string|nil
local function from_include_dir(path, root)
  local dir = ftpath.parent(path)
  while pathutil.same(dir, root) or pathutil.under(dir, root) do
    -- the folders above the including file are a guess good enough to read, not to write
    if INCLUDE_DIRS[ftpath.basename(dir):lower()] then return pathutil.relative(path, dir) end
    if pathutil.same(dir, root) then break end
    dir = ftpath.parent(dir)
  end
  return nil
end

---@internal
---@param path string
---@return string|nil  nil: not to be written in an include line, or on another drive
local function writable(path)
  if path:find('[\\">]') or path:match("^/") or path:match("^%a:") then return nil end
  return path
end

---Walk the include in one line of a file that was at `from_file` when it was written, if it starts there.
---@param text string
---@param from_file string
---@param fn fun(col: integer, target: string, found: FiletreeRefOwnImport)
function M.each_own_import(text, from_file, fn)
  local col, path, quoted = include_of(text)
  if not col or not quoted then return end
  ---@cast path -? it comes with `col`
  local resolved = pathutil.abs(ftpath.parent(from_file) .. "/" .. path)
  fn(col, path, { resolved = resolved, candidates = { resolved }, beside = false })
end

---The include `link` of a moved file, written for where the file is now.
---@param link FiletreeOutgoingLink
---@param dest string  where its target is now
---@param ctx { target_moved?: boolean }
---@return string|nil  nil: it stays
function M.retarget_link(link, dest, ctx)
  local dir = ftpath.parent(link.file)
  local now = pathutil.abs(dir .. "/" .. link.target)
  if pathutil.same(now, dest) then return nil end
  -- it never started at the file: an include folder of the build
  if not ctx.target_moved and not on_disk(dest) then return nil end
  local rel = pathutil.relative(dest, dir)
  if link.target:sub(1, 2) == "./" and rel:sub(1, 1) ~= "." then rel = "./" .. rel end
  return writable(rel)
end

---@param old_path string
---@param ctx FiletreeRefCtx
---@return FiletreeRefPlan|nil
function M.plan(old_path, ctx)
  local name = ftpath.basename(old_path)
  if name == "" then return nil end
  local ext = name:match("%.([%w+]+)$")
  -- anything can be included, but a readme is not
  if not ctx.is_dir and (not ext or not vim.tbl_contains(M.extensions, ext:lower())) then
    return nil
  end
  local root = pathutil.abs(ctx.root)
  local wanted = pathutil.abs(old_path)

  ---@param path string
  ---@return boolean
  local function hit(path)
    return pathutil.same(path, wanted) or (ctx.is_dir and pathutil.under(path, wanted))
  end

  ---Whether the build finds `path` there: on disk, or moved away before the search.
  ---@param path string
  ---@return boolean
  local function found(path)
    if ctx.now_at and hit(path) then
      if not ctx.is_dir then return true end
      return on_disk(pathutil.remap_under(path, wanted, pathutil.abs(ctx.now_at)))
    end
    return on_disk(path)
  end

  ---The include folders an include in `file` may start at, the closest first.
  ---@param file string
  ---@return string[]
  local function starts(file)
    local out, seen = {}, {}
    local function add(dir)
      local key = pathutil.key(dir)
      if not seen[key] then
        seen[key] = true
        out[#out + 1] = dir
      end
    end
    -- those above the file, with the include folders beside them
    local dir = ftpath.parent(file)
    while pathutil.same(dir, root) or pathutil.under(dir, root) do
      add(dir)
      for beside in pairs(INCLUDE_DIRS) do
        if on_disk(dir .. "/" .. beside) then add(dir .. "/" .. beside) end
      end
      if pathutil.same(dir, root) then break end
      dir = ftpath.parent(dir)
    end
    -- those above what is moved
    dir = ctx.is_dir and wanted or ftpath.parent(wanted)
    while pathutil.under(dir, root) and not pathutil.same(dir, root) do
      if starts_at(dir, file, root) then add(dir) end
      dir = ftpath.parent(dir)
    end
    return out
  end

  local starts_of = {} ---@type table<string, string[]>

  return {
    needles = { name },
    extensions = M.extensions,

    extract = function(file, lineno, text)
      local col, path, quoted = include_of(text)
      if not col or not path then return {} end

      local resolved, start
      if quoted then
        local beside = pathutil.abs(ftpath.parent(file) .. "/" .. path)
        if found(beside) then
          if not hit(beside) then return {} end
          resolved = beside
        end
      end
      if not resolved then
        local dir = ftpath.parent(file)
        starts_of[dir] = starts_of[dir] or starts(file)
        for _, from in ipairs(starts_of[dir]) do
          local at = pathutil.abs(from .. "/" .. path)
          if found(at) then
            -- two folders have it, and which one the build asks first is not known
            if resolved and not pathutil.same(resolved, at) then return {} end
            resolved, start = resolved or at, start or from
          end
        end
        if not resolved or not hit(resolved) then return {} end
      end

      return {
        {
          file = file,
          line = lineno,
          col = col,
          text = text,
          target = path,
          provider = M.name,
          source = old_path,
          kind = start and (quoted and "include" or "system") or "relative",
          resolved = resolved,
          start = start,
          display = string.format("%s:%d: %s", ftpath.relative(file), lineno, vim.trim(text)),
        },
      }
    end,

    retarget = function(ref, new_path)
      local dest = pathutil.abs(new_path)
      if ctx.is_dir then dest = pathutil.remap_under(ref.resolved, wanted, dest) end

      if ref.kind ~= "relative" then
        local start = ref.start
        -- the include folder itself was renamed, or lies in what was
        if ctx.is_dir and (pathutil.same(start, wanted) or pathutil.under(start, wanted)) then
          start = pathutil.same(start, wanted) and pathutil.abs(new_path)
            or pathutil.remap_under(start, wanted, pathutil.abs(new_path))
        end
        if pathutil.under(dest, start) then return writable(pathutil.relative(dest, start)) end
        local other = from_include_dir(dest, root)
        if other or ref.kind == "system" then return other and writable(other) end
      end

      local rel = pathutil.relative(dest, ftpath.parent(ref.file))
      if ref.target:sub(1, 2) == "./" and rel:sub(1, 1) ~= "." then rel = "./" .. rel end
      return writable(rel)
    end,
  }
end

return M
