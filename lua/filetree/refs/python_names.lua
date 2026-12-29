---@module 'filetree.refs.python_names'
--- What Python calls a file: the dotted names of a path, and the import statements of a line.
---
--- Taken over from neotree-fs-refactor.nvim (`core/moves.lua`, `core/python_from.lua`).

local ftpath = require("filetree.util.path")
local pathutil = require("filetree.refs.pathutil")

local M = {}

---@internal
---@param path string
---@return boolean
local function exists(path)
  return vim.uv.fs_stat(path) ~= nil
end

---@internal
---The part of `path` below `dir` with its leading "/", "" for `dir` itself, nil elsewhere.
---@param path string
---@param dir string
---@return string|nil
local function rest_below(path, dir)
  local p, d = pathutil.key(path), pathutil.key(dir)
  if p == d then return "" end
  return p:sub(1, #d + 1) == d .. "/" and path:sub(#dir + 1) or nil
end

---The path a module name stands for: without its extension and "/__init__".
---@param path string
---@return string
function M.stem(path)
  return (path:gsub("%.pyi?$", ""):gsub("/__init__$", ""))
end

---@param path string  without extension
---@return boolean
function M.is_file(path)
  return exists(path .. ".py") or exists(path .. ".pyi")
end

---@param dir string
---@return boolean
function M.is_package(dir)
  return M.is_file(dir .. "/__init__")
end

---@param dir string
---@return boolean
function M.holds_modules(dir)
  for name in vim.fs.dir(dir) do
    if name:match("%.pyi?$") then return true end
  end
  return false
end

---Whether `name` can stand in an import.
---@param name string
---@return boolean
function M.is_name(name)
  return name:match("^[%a_\128-\255][%w_\128-\255]*$") ~= nil
end

---The dotted name of `path` (without extension) counted from `dir`.
---@param dir string
---@param path string
---@return string|nil  nil when it is `dir` itself, lies elsewhere or cannot be named
function M.below(dir, path)
  local rest = rest_below(path, dir)
  if not rest or rest == "" then return nil end
  local parts = vim.split(rest:sub(2), "/", { plain = true })
  for _, part in ipairs(parts) do
    if not M.is_name(part) then return nil end
  end
  return table.concat(parts, ".")
end

---The directory the absolute names of a path start at when that is not the project: the innermost "src",
---or one with a pyproject.toml or setup.py.
---@param path string
---@param root string
---@return string|nil source
---@return string|nil scope  directory of the files that import from there
function M.source_root(path, root)
  local dir = ftpath.parent(path)
  while rest_below(dir, root) and not pathutil.same(dir, root) do
    if ftpath.basename(dir) == "src" then
      return dir, ftpath.parent(dir)
    elseif exists(dir .. "/pyproject.toml") or exists(dir .. "/setup.py") then
      return dir, dir
    end
    dir = ftpath.parent(dir)
  end
  return nil
end

---@internal
---The absolute name of a module. A package tells where its names start: at the outermost directory with an
---__init__.py. Otherwise that is the project.
---@param path string
---@param package string  the directory the module lies in, or the package itself
---@param root string
---@return string|nil
local function absolute(path, package, root)
  if not M.is_package(package) then return M.below(M.source_root(path, root) or root, path) end
  local parent = ftpath.parent(package)
  while M.is_package(parent) and parent ~= package do
    package, parent = parent, ftpath.parent(parent)
  end
  return M.below(parent, path)
end

---The name the files of `dir` import a module or package by: with leading dots, or the absolute one when no
---package holds both.
---@param target string  without extension
---@param dir string
---@param opts { base: string, package: string, named: boolean, root: string }
---  `base`: where the dots of the import led to; `package`: the directory the module lies in, or the package
---  itself; `named`: whether the import names it (not only dots)
---@return string|nil name  nil when there is none
function M.dotted(target, dir, opts)
  -- The innermost directory that holds both. "from . import foo" is not "from ..foo import foo": a module is
  -- named from the directory it lies in.
  local common, depth = dir, 0
  while not rest_below(target, common) do
    local up = ftpath.parent(common)
    if up == common or up == "" then return nil end
    common, depth = up, depth + 1
  end
  if opts.named and pathutil.same(common, target) and M.is_file(target) then
    common, depth = ftpath.parent(target), depth + 1
  end

  -- Dots only lead through packages. What the import went through before was one.
  local in_package = rest_below(common, opts.base) ~= nil or M.is_package(common)
  local outside = not rest_below(common, opts.root) or pathutil.same(common, opts.root)
  if not in_package and (M.is_package(opts.package) or outside) then
    return absolute(target, opts.package, opts.root)
  end

  local below = ""
  if not pathutil.same(common, target) then
    local found = M.below(common, target)
    if not found then return nil end
    below = found
  end
  return ("."):rep(depth + 1) .. below
end

---Where a relative module leads to from `dir`.
---@param dir string
---@param module string  ".", "..pkg.mod"
---@return string target  without extension
---@return string base    where the dots alone lead to
---@return boolean named
function M.relative_target(dir, module)
  local dots, names = module:match("^(%.+)(.*)$")
  local base = dir
  for _ = 2, #dots do
    base = ftpath.parent(base)
  end
  if names == "" then return base, base, false end
  return pathutil.abs(base .. "/" .. names:gsub("%.", "/")), base, true
end

---Whether a package binds a name to something else than its module of that name: after
---"from .mod import mod" in its __init__.py, "from pkg import mod" is not the module.
---@param package string
---@param name string
---@return boolean
function M.binds(package, name)
  local ok, lines = pcall(vim.fn.readfile, package .. "/__init__.py")
  if not ok or #lines == 0 then return false end
  local text = "\n" .. table.concat(lines, "\n"):gsub("\r", ""):gsub("#[^\n]*", "")
  local whole = name .. "%f[^%w_\128-\255]"
  for _, start in ipairs({ "def%s+", "async%s+def%s+", "class%s+" }) do
    if text:find("\n" .. start .. whole) then return true end
  end
  if
    text:find("\n" .. whole .. "%s*[:=]") or text:find("%f[%w_]import%s+[%w_.]+%s+as%s+" .. whole)
  then
    return true
  end
  -- The names of a statement in one line, also those between parentheses
  text = text:gsub("(import%s*)(%b())", function(import, names)
    return import .. " " .. names:sub(2, -2):gsub("%s+", " ")
  end)
  for module, names in text:gmatch("%f[%w_]from%s+([%w_%.\128-\255]+)[ \t]+import%f[^%w_]([^\n;]*)") do
    for item in vim.gsplit(names, ",", { plain = true }) do
      local imported, alias = item:match("^%s*([%w_\128-\255]+)%s*(.-)%s*$")
      alias = alias and alias:match("^as%s+(.+)$") or imported
      if alias == name and not (module == "." and imported == name) then return true end
    end
  end
  return false
end

-- ── Statements ────────────────────────────────────────────────────────────────

---One name behind `import`, as it is written.
---@class FiletreePythonItem
---@field text string    with the blanks around it
---@field name? string   nil: something else than a name
---@field col integer    column of the name (of the text without one)
---@field alias string   " as m" with its blanks, "" without one

---`from <module> import <names>` in one line, or a further line of one.
---@class FiletreePythonFrom
---@field col integer          where the statement starts
---@field text string          up to its last character
---@field module string
---@field module_col integer
---@field names_col integer
---@field open string          what stands before the first name: " ", " ("
---@field close string         what stands behind the last one: "", ")"
---@field items FiletreePythonItem[]
---@field parentheses boolean  the names stand in parentheses
---@field goes_on boolean      the next line belongs to it

local STATEMENT = "%f[%w_]from%s+()([%w_%.\128-\255]+)()%s+import%f[^%w_]()"
local NAME = "[%w_\128-\255]+"

---@internal
---@param names string  from behind "import" up to a comment, a ";" or the end of the line
---@param col integer   where `names` starts
---@param parentheses boolean
---@return FiletreePythonItem[] items, string open, string close, boolean parentheses, boolean goes_on
local function read_names(names, col, parentheses)
  local open, body, close = names:match("^(%s*%(?%s*)([^)\\\r]*)(.*)$")
  local list, blanks = body:match("^(.-)([%s,]*)$")
  close = blanks .. close
  parentheses = parentheses or open:find("(", 1, true) ~= nil
  local goes_on
  if parentheses then
    goes_on = close:find(")", 1, true) == nil
  else
    goes_on = close:find("\\", 1, true) ~= nil
  end
  local items, at = {}, col + #open
  for _, text in ipairs(list ~= "" and vim.split(list, ",", { plain = true }) or {}) do
    local space, name, rest = text:match("^(%s*)(" .. NAME .. ")(.*)$")
    if not name or not (rest:match("^%s*$") or rest:match("^%s+as%s+" .. NAME .. "%s*$")) then
      space, name, rest = "", nil, ""
    end
    items[#items + 1] =
      { text = text, name = name, col = at + #space, alias = (rest:gsub("%s+$", "")) }
    at = at + #text + 1
  end
  return items, open, (close:gsub("%s+$", "")), parentheses, goes_on
end

---Every `from … import …` of a line.
---@param line string
---@return FiletreePythonFrom[]
function M.from_statements(line)
  local out, pos = {}, 1
  local code = line:match("^[^#]*")
  while true do
    local start, _, module_col, module, _, names_col = code:find(STATEMENT, pos)
    if not start then return out end
    local names = code:match("^[^;]*", names_col)
    local items, open, close, parentheses, goes_on = read_names(names, names_col, false)
    out[#out + 1] = {
      col = start,
      text = (code:sub(start, names_col + #names - 1):gsub("%s+$", "")),
      module = module,
      module_col = module_col,
      names_col = names_col,
      open = open,
      close = close,
      items = items,
      parentheses = parentheses,
      goes_on = goes_on,
    }
    pos = names_col + #names
  end
end

-- How far up the start of a statement is looked for.
local MAX_LINES = 400

---The statement a line of names belongs to, with the names of that line.
---@param lines string[]
---@param lineno integer
---@return FiletreePythonFrom|nil
function M.further_line(lines, lineno)
  local backslashes = true
  for i = lineno - 1, math.max(1, lineno - MAX_LINES), -1 do
    local statements = M.from_statements(lines[i])
    local last = statements[#statements]
    if last then
      if not last.goes_on or not (last.parentheses or backslashes) then return nil end
      local names = lines[lineno]:match("^[^#;]*")
      local items, open, close, _, goes_on = read_names(names, 1, last.parentheses)
      return vim.tbl_extend("force", last, {
        items = items,
        open = open,
        close = close,
        goes_on = goes_on,
      })
    end
    local code = lines[i]:match("^[^#]*")
    if code:find("[^%w_,%s\\\128-\255]") then return nil end
    backslashes = backslashes and code:find("\\%s*$") ~= nil
  end
  return nil
end

---The lines with comments and the text of strings blanked, every column where it was. What an f-string
---has in braces is code and stays.
---@param lines string[]
---@return string[]
function M.code_of(lines)
  local out = {}
  local quote, raw, formatted = nil, false, false ---@type string|nil, boolean, boolean
  local depth = 0
  for i, line in ipairs(lines) do
    local kept, pos = {}, 1
    while pos <= #line do
      local char = line:sub(pos, pos)
      local keep, step = char, 1
      if quote and depth == 0 then
        keep = " "
        if char == "\\" and not raw then
          step = 2
        elseif char == "\\" and line:sub(pos + 1, pos + 1) == quote:sub(1, 1) then
          step = 2
        elseif line:sub(pos, pos + #quote - 1) == quote then
          step, quote = #quote, nil
        elseif formatted and line:sub(pos, pos + 1) == "{{" then
          step = 2
        elseif formatted and char == "{" then
          keep, depth = "{", 1
        end
      elseif quote then
        if char == "{" then depth = depth + 1 end
        if char == "}" then depth = depth - 1 end
      elseif char == "#" then
        keep, step = " ", #line - pos + 1
      elseif char == '"' or char == "'" then
        local three = char:rep(3)
        quote = line:sub(pos, pos + 2) == three and three or char
        local prefix = line:sub(1, pos - 1):match("%f[%w_](%a+)$") or ""
        raw = prefix:lower():find("r", 1, true) ~= nil
        formatted = prefix:lower():find("[ft]") ~= nil
        keep, step, depth = " ", #quote, 0
      end
      kept[#kept + 1] = step == 1 and keep or (" "):rep(math.min(step, #line - pos + 1))
      pos = pos + step
    end
    -- a string in single quotes ends with its line, unless that ends in a backslash
    if quote and #quote == 1 and line:sub(-1) ~= "\\" then
      quote, depth = nil, 0
    end
    out[i] = table.concat(kept)
  end
  return out
end

return M
