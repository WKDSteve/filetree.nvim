---@module 'filetree.refs.providers.go'
--- Import paths of Go: `import "example.com/app/util"`, alone or in a block.
---
--- An import names a folder, by the module path in the closest `go.mod` above it.
--- So only a renamed or moved folder changes one; which file of a package a name
--- comes from is written nowhere. The package keeps its name (`package util`
--- stands in its files), and with it every use in the code.

local ftpath = require("filetree.util.path")
local pathutil = require("filetree.refs.pathutil")

local M = {}

M.name = "go"
M.extensions = { "go" }

---@internal
---The module path in the go.mod of `dir`.
---@param dir string
---@return string|nil
local function module_in(dir)
  local file = dir .. "/go.mod"
  if not vim.uv.fs_stat(file) then return nil end
  local ok, lines = pcall(vim.fn.readfile, file, "", 200)
  for _, line in ipairs(ok and lines or {}) do
    local path = line:match('^%s*module%s+"?([^%s"]+)')
    if path then return path end
  end
  return nil
end

---@internal
---The import path of the package in `dir`.
---@param dir string
---@return string|nil path, string|nil module_dir
local function import_path(dir)
  local at = dir
  while true do
    local module = module_in(at)
    if module then
      if pathutil.same(at, dir) then return module, at end
      return module .. "/" .. pathutil.relative(dir, at), at
    end
    local up = ftpath.parent(at)
    if up == at or up == "" or up == "." then return nil end
    at = up
  end
end

---@internal
---The import path in a line: `import x "path"`, or a line of an import block.
---@param text string
---@return integer|nil col, string|nil path
local function import_of(text)
  for _, lead in ipairs({ "^%s*import%s*%(?%s*", "^%s*" }) do
    for _, alias in ipairs({ "", "[%w_\128-\255]+%s+", "%.%s*" }) do
      local before, path, after =
        text:match("^(" .. lead:sub(2) .. alias .. '["`])([^"`]+)["`](.*)$')
      -- nothing but a comment follows an import, so a string of a call is none
      if before and after:match("^%s*[;)]?%s*$") or before and after:match("^%s*;?%s*/[/*]") then
        return #before + 1, path
      end
    end
  end
  return nil
end

---@param old_path string
---@param ctx FiletreeRefCtx
---@return FiletreeRefPlan|nil
function M.plan(old_path, ctx)
  if not ctx.is_dir then return nil end
  local wanted = pathutil.abs(old_path)
  -- a module brings its path along
  if module_in(ctx.now_at and pathutil.abs(ctx.now_at) or wanted) then return nil end
  local old = import_path(wanted)
  if not old then return nil end

  return {
    needles = { old },
    extensions = M.extensions,

    extract = function(file, lineno, text)
      local col, path = import_of(text)
      if not col or not path then return {} end
      if path ~= old and path:sub(1, #old + 1) ~= old .. "/" then return {} end
      -- a module of its own below the folder
      local below = path:sub(#old + 2)
      local now = ctx.now_at and pathutil.abs(ctx.now_at) or wanted
      while below ~= "" do
        if module_in(now .. "/" .. below) then return {} end
        below = below:match("^(.*)/[^/]*$") or ""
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
          resolved = wanted .. path:sub(#old + 1),
          display = string.format("%s:%d: %s", ftpath.relative(file), lineno, vim.trim(text)),
        },
      }
    end,

    retarget = function(ref, new_path)
      local new = import_path(pathutil.abs(new_path))
      -- what the compiler takes in an import path
      if not new or new:find("[^%w%-%._~/+\128-\255]") then return nil end
      return new .. ref.target:sub(#old + 1)
    end,
  }
end

return M
