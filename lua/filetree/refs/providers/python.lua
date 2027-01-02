---@module 'filetree.refs.providers.python'
--- Python `import` reference provider.
---
--- Covers absolute imports (`import a.b.c`, `import a.b as c`,
--- `from a.b import x`), relative ones (`from .sibling import x`,
--- `from ..pkg.mod import x`) and a module that is imported by its name from
--- its package (`from . import mod`, `from pkg import mod`), also in a list
--- over several lines. After `import a.b.c` the code goes on saying
--- `a.b.c.f()`: those uses follow in the same file.
---
--- Absolute module names start at the nearest project root, or below it at a
--- `src/` or a directory with a `pyproject.toml`/`setup.py`. Relative imports
--- are anchored at the importing file's own package: `.` is its directory,
--- each additional dot climbs one level.
---
--- A module that leaves the package its relative import climbed to is reached
--- with more dots while a package holds both files, and by its absolute name
--- otherwise. A new path no import can name (`my-mod.py`) is reported as "not
--- rewritable" and left alone.

local ftpath = require("filetree.util.path")
local names = require("filetree.refs.python_names")
local pathutil = require("filetree.refs.pathutil")

local M = {}

M.name = "python"

---Files that can hold Python imports.
local EXTENSIONS = { "py", "pyi" }
M.extensions = EXTENSIONS

---Absolute `.py` path → dotted module name relative to the nearest project
---root.
---@param abs_path string
---@param root string
---@return string?  nil when no import can name it
function M.module_name(abs_path, root)
  return names.below(pathutil.abs(root), names.stem(pathutil.abs(abs_path)))
end

---@internal
---Walk the modules of an `import a.b, c as d` line.
---@param text string
---@param fn fun(col: integer, mod: string, plain: boolean)  `plain`: without an `as`
local function each_import(text, fn)
  local _, _, prefix, list = text:find("^(%s*import%s+)([^#;]+)")
  if not prefix then return end
  local pos = 1
  while pos <= #list do
    local comma = list:find(",", pos, true)
    local chunk_end = (comma or #list + 1) - 1
    local lead, mod, rest = list:sub(pos, chunk_end):match("^(%s*)([%.%w_\128-\255]+)(.*)$")
    if mod then fn(#prefix + pos + #lead, mod, rest:match("^%s+as%s") == nil) end
    pos = chunk_end + 2
  end
end

---@internal
---Walk the places where code uses the module it imported as `name`: "name.x" anywhere, and the bare name
---where it can only be a value ("reload(name)").
---@param text string  code alone, see `names.code_of`
---@param from integer  column to start at
---@param name string
---@param fn fun(col: integer)
local function each_use(text, from, name, fn)
  local word = "%f[%w_\128-\255]" .. vim.pesc(name) .. "%f[^%w_\128-\255]"
  local s, e = text:find(word, from)
  while s do
    local before, after = text:sub(1, s - 1), text:sub(e + 1)
    if not before:match("%.%s*$") then
      local value = (before:match("[%(%[{,=:]%s*$") or before:match("%f[%w_]return%s+$"))
        and (after:match("^%s*[%)%]},]") or after:match("^%s*$") or after:match("^%s*#"))
      if after:match("^%.[%a_\128-\255]") or value then fn(s) end
    end
    s, e = text:find(word, e + 1)
  end
end

---@internal
---Whether a line gives `name` another meaning: a parameter, a variable, a loop, an `as`. Which of the uses
---then still mean the module is not to be told line by line.
---@param code string
---@param name string
---@return boolean
local function rebinds(code, name)
  local word = "%f[%w_\128-\255]" .. vim.pesc(name) .. "%f[^%w_\128-\255]"
  if not code:find(word) then return false end
  if code:find("^%s*" .. word .. "%s*=[^=]") or code:find("^%s*" .. word .. "%s*:[^=]*=") then
    return true
  end
  if code:find("%f[%w_]as%s+" .. word) or code:find("%f[%w_]global%s+" .. word) then return true end
  if code:find("%f[%w_]for%s[^:]-" .. word .. "[^:]-%sin%s") then return true end
  local params = code:match("%f[%w_]def%s+[^(]*(%(.*)$")
  if params and params:find("[(,*]%s*" .. word .. "%s*[,):=]") then return true end
  local args = code:match("%f[%w_]lambda%f[^%w_]([^:]*):")
  return args ~= nil and ("," .. args .. ","):find("[,*]%s*" .. word .. "%s*[,=]") ~= nil
end

---@class FiletreePythonStart
---@field dir string     where an absolute name starts
---@field own boolean    a `src/` or the like, not the project
---@field scope? string  only the files below it import from there

---@param old_path string
---@param ctx FiletreeRefCtx
---@return FiletreeRefPlan|nil
function M.plan(old_path, ctx)
  if not ctx.is_dir and not old_path:match("%.pyi?$") then return nil end
  local root = pathutil.abs(ctx.root)
  local stem = names.stem(pathutil.abs(old_path))
  local last, package = ftpath.basename(stem), ftpath.parent(stem)
  if last == "" or pathutil.same(stem, root) then return nil end

  -- Asked once, while the path is still there: `retarget` runs after the move.
  local place = ctx.now_at and names.stem(pathutil.abs(ctx.now_at)) or stem
  local is_package = names.is_package(place)
  local file_beside = names.is_file(stem)
  -- A directory without Python in it is not what is imported: "import json" has nothing to do with a renamed
  -- json/ full of data. A module comes before a plain directory of its name, a package before the module.
  local importable
  if ctx.is_dir then
    importable = is_package or (not file_beside and names.holds_modules(place))
  else
    importable = not is_package or old_path:match("/__init__%.pyi?$") ~= nil
  end
  local by_name = importable
    and not (names.is_file(package) and not names.is_package(package))
    and not names.binds(package, last)

  ---@type FiletreePythonStart[]
  local starts = { { dir = root, own = false } }
  local source, scope = names.source_root(stem, root)
  if source then starts[2] = { dir = source, own = true, scope = scope } end

  ---@param path string  without extension
  ---@return string|nil resolved  nil: something else
  local function points_at(path)
    if pathutil.same(path, stem) then return importable and stem or nil end
    if not ctx.is_dir or not pathutil.under(path, stem) then return nil end
    -- json.decoder is not in a json/ full of data
    return (importable or names.is_file(path) or vim.uv.fs_stat(path)) and path or nil
  end

  ---Every place the absolute name `mod` may stand for, the project first.
  ---@param mod string
  ---@param file string
  ---@param fn fun(path: string, start: FiletreePythonStart): boolean|nil
  local function each_reading(mod, file, fn)
    local rest = "/" .. mod:gsub("%.", "/")
    for _, start in ipairs(starts) do
      local path = start.dir .. rest
      if not start.own then
        if fn(path, start) then return end
        if names.is_file(path) or vim.uv.fs_stat(path) then return end
      elseif pathutil.under(file, start.scope) and fn(path, start) then
        return
      end
    end
  end

  local word = "%f[%w_\128-\255]" .. vim.pesc(last) .. "%f[^%w_\128-\255]"
  ---Whether a line may hold nothing but imported names, the one looked for among them.
  ---@param text string
  ---@return boolean
  local function may_go_on(text)
    local code = text:match("^[^#;]*")
    return code:find(word) ~= nil and not code:find("[^%w_,%s()\\\128-\255]")
  end

  local read_file, read_lines, read_names ---@type string|nil, string[], { name: string, start: FiletreePythonStart }[]|nil
  local read_code = {} ---@type string[]
  ---The lines of the file that is searched right now, read once.
  ---@param file string
  ---@return string[]
  local function lines_of(file)
    if read_file ~= file then
      read_file, read_lines = file, require("filetree.refs.scan").lines_of(file) or {}
      read_names = nil
    end
    return read_lines
  end

  ---The names a file uses the module or package by: those of its plain imports, as far as `old_path`.
  ---@param file string
  ---@return { name: string, start: FiletreePythonStart }[]
  local function names_in(file)
    local lines = lines_of(file)
    if read_names then return read_names end
    local found, seen = {}, {}
    read_code = names.code_of(lines)
    for _, line in ipairs(read_code) do
      if line:find(last, 1, true) and line:match("^%s*import%s") then
        each_import(line, function(_, mod, plain)
          if not plain then return end
          each_reading(mod, file, function(path, start)
            if not points_at(path) then return false end
            local name = names.below(start.dir, stem)
            if name and not seen[name] then
              seen[name] = true
              found[#found + 1] = { name = name, start = start }
            end
            return true
          end)
        end)
      end
    end
    read_names = vim.tbl_filter(function(used)
      for _, code in ipairs(read_code) do
        if rebinds(code, used.name) then return false end
      end
      return true
    end, found)
    return read_names
  end

  return {
    needles = { last },
    extensions = EXTENSIONS,

    extract = function(file, lineno, text)
      local refs = {}

      ---@param col integer
      ---@param target string
      ---@param more table
      local function add(col, target, more)
        refs[#refs + 1] = vim.tbl_extend("force", {
          file = file,
          line = lineno,
          col = col,
          text = text,
          target = target,
          provider = M.name,
          source = old_path,
          found_in = file,
          display = string.format("%s:%d: %s", ftpath.relative(file), lineno, vim.trim(text)),
        }, more)
      end

      ---@param col integer
      ---@param mod string
      local function module(col, mod)
        -- most imports are of something else: settled before the disk is asked
        if not ("." .. mod .. "."):find("." .. last .. ".", 1, true) then return end
        if mod:sub(1, 1) == "." then
          local path, base, named = names.relative_target(ftpath.parent(file), mod)
          local resolved = named and points_at(path)
          if resolved then add(col, mod, { relative = true, base = base, resolved = resolved }) end
          return
        end
        each_reading(mod, file, function(path, start)
          local resolved = points_at(path)
          if resolved then add(col, mod, { start = start, resolved = resolved }) end
          return resolved ~= nil
        end)
      end

      ---The names behind `import`: one of them may be the module itself.
      ---@param statement FiletreePythonFrom
      ---@param further boolean
      local function imported(statement, further)
        if not by_name then return end
        for i, item in ipairs(statement.items) do
          if item.name == last then
            local more = { statement = statement, item = i, further = further, resolved = stem }
            if statement.module:sub(1, 1) == "." then
              local path, base = names.relative_target(ftpath.parent(file), statement.module)
              more.relative, more.base = true, base
              if pathutil.same(path, package) then add(item.col, item.name, more) end
            else
              each_reading(statement.module, file, function(path, start)
                if not pathutil.same(path, package) then return false end
                more.start = start
                add(item.col, item.name, more)
                return true
              end)
            end
          end
        end
      end

      -- what the imported module is used for; an import line only behind a ";"
      if text:find(word) then
        local from = 1
        if text:match("^%s*import%s") then from = (text:find(";", 1, true) or #text) + 1 end
        if text:match("^%s*from%s") then from = #text + 1 end
        for _, used in ipairs(from <= #text and names_in(file) or {}) do
          each_use(read_code[lineno] or "", from, used.name, function(col)
            add(col, used.name, { start = used.start, resolved = stem })
          end)
        end
      end

      local statements = names.from_statements(text)
      for _, statement in ipairs(statements) do
        module(statement.module_col, statement.module)
        imported(statement, false)
      end
      if #statements > 0 then return refs end
      if text:match("^%s*import%s") then
        each_import(text, module)
      elseif by_name and may_go_on(text) then
        local statement = names.further_line(lines_of(file), lineno)
        if statement then imported(statement, true) end
      end
      return refs
    end,

    retarget = function(ref, new_path)
      if not ctx.is_dir and not new_path:match("%.pyi?$") then return nil end
      local new_stem = names.stem(pathutil.abs(new_path))
      local here = ftpath.parent(ref.file)

      ---@param path string
      ---@return string
      local function carried(path)
        return ctx.is_dir
            and pathutil.under(path, stem)
            and pathutil.remap_under(path, stem, new_stem)
          or path
      end

      ---The name of `dest`, the way the reference counts it.
      ---@param dest string
      ---@param holder string  see `package` of `python_names.dotted`
      ---@param named boolean
      ---@return string|nil
      local function name_of(dest, holder, named)
        if ref.relative then
          return names.dotted(dest, here, {
            base = carried(ref.base),
            package = holder,
            named = named,
            root = root,
          })
        end
        local start = ref.start.own and names.source_root(dest, root) or root
        if pathutil.same(dest, start) then return "" end
        return names.below(start, dest)
      end

      if not ref.item then
        local dest = carried(ref.resolved)
        if pathutil.same(ref.resolved, stem) then dest = new_stem end
        if ref.relative then
          -- moved along: it leads there as it is
          local now = names.relative_target(here, ref.target)
          if pathutil.same(now, dest) then return ref.target end
        end
        local name = name_of(dest, names.is_package(dest) and dest or ftpath.parent(dest), true)
        return name ~= "" and name or nil
      end

      local item = ref.statement.items[ref.item]
      local new_name, new_package = ftpath.basename(new_stem), ftpath.parent(new_stem)
      if not names.is_name(new_name) then return nil end
      -- The file goes on using the name it had
      local alias = (item.alias == "" and new_name ~= item.name) and " as " .. item.name or ""
      local function in_place()
        return new_name .. alias
      end
      if pathutil.same(new_package, package) then return in_place() end
      if ref.relative then
        local now = names.relative_target(here, ref.statement.module)
        if pathutil.same(now, new_package) then return in_place() end
      end

      -- It went to another package: a statement of its own. No name can be taken out of one that goes on in
      -- another line: it may be the only one, and what is on the other lines is not known here.
      if ref.further or ref.statement.goes_on then return nil end
      local module = name_of(new_package, new_package, false)
      if not module then return nil end
      -- What stays behind is counted from where the file is, and that has changed as well.
      if #ref.statement.items > 1 and not pathutil.same(ref.file, ref.found_in) then return nil end
      ref.leaves = { module = module, text = new_name .. (alias ~= "" and alias or item.alias) }
      return in_place()
    end,
  }
end

---@internal
---One edit for a whole statement that names leave.
---@param refs FiletreeRef[]  what changes in it
---@param statement FiletreePythonFrom
---@return FiletreeRef
local function whole_statement(refs, statement)
  local by_item, module = {}, statement.module
  for _, ref in ipairs(refs) do
    if ref.item then
      by_item[ref.item] = ref
    else
      module = ref.new_target
    end
  end
  local kept, order, gone = {}, {}, {}
  for i, item in ipairs(statement.items) do
    local ref = by_item[i]
    if not ref then
      kept[#kept + 1] = item.text
    elseif not ref.leaves then
      kept[#kept + 1] = item.text:gsub("^(%s*)" .. vim.pesc(item.name), function(space)
        return space .. ref.new_target
      end)
    else
      local to = ref.leaves.module
      if not gone[to] then
        gone[to] = {}
        order[#order + 1] = to
      end
      table.insert(gone[to], ref.leaves.text)
    end
  end

  local out = {}
  if #kept > 0 then
    kept[1] = kept[1]:gsub("^%s+", "")
    local before = statement.text:sub(1, statement.module_col - statement.col)
    local between = statement.text:sub(
      statement.module_col - statement.col + #statement.module + 1,
      statement.names_col - statement.col
    )
    local list = statement.open .. table.concat(kept, ",") .. statement.close
    out[1] = (before .. module .. between .. list):gsub("%s+$", "")
  end
  for _, to in ipairs(order) do
    out[#out + 1] = (to ~= "" and "from " .. to .. " " or "")
      .. "import "
      .. table.concat(gone[to], ", ")
  end

  local first = refs[1]
  first.col, first.target = statement.col, statement.text
  first.new_target = table.concat(out, "; ")
  first.item, first.leaves = nil, nil
  return first
end

---Put the edits together that belong into one: names that leave a statement need it as a whole.
---@param refs FiletreeRef[]  of this provider, `new_target` set
---@return FiletreeRef[]
function M.settle(refs)
  -- the statements that names leave, by the line they stand in
  local left = {}
  for _, ref in ipairs(refs) do
    if ref.leaves then
      local line = ref.file .. "\0" .. ref.line
      left[line] = left[line] or {}
      left[line][ref.statement.col] = { statement = ref.statement, refs = {} }
    end
  end
  if not next(left) then return refs end

  local out, groups = {}, {}
  for _, ref in ipairs(refs) do
    local mine
    for col, group in pairs(left[ref.file .. "\0" .. ref.line] or {}) do
      if ref.col >= col and ref.col < col + #group.statement.text then mine = group end
    end
    if mine then
      if #mine.refs == 0 then groups[#groups + 1] = mine end
      table.insert(mine.refs, ref)
    else
      out[#out + 1] = ref
    end
  end
  for _, group in ipairs(groups) do
    out[#out + 1] = whole_statement(group.refs, group.statement)
  end
  return out
end

-- ── A moved file's own imports ────────────────────────────────────────────────

---Walk the relative imports in one line of a file that was at `from_file` when they were written.
---@param text string
---@param from_file string
---@param fn fun(col: integer, target: string, found: FiletreeRefOwnImport)
function M.each_own_import(text, from_file, fn)
  for _, statement in ipairs(names.from_statements(text)) do
    if statement.module:sub(1, 1) == "." then
      local path, base, named = names.relative_target(ftpath.parent(from_file), statement.module)
      -- The modules it may take out of the package by their names
      local modules = {}
      for _, item in ipairs(statement.items) do
        if item.name then
          local module = path .. "/" .. item.name
          modules[#modules + 1] = { module .. ".py", module .. ".pyi", module }
        end
      end
      fn(statement.module_col, statement.module, {
        resolved = path,
        candidates = named and { path .. ".py", path .. ".pyi" } or {},
        beside = named and names.is_file(path) and not names.is_package(path),
        base = base,
        modules = modules,
      })
    end
  end
end

---The import `link` of a moved file, written for where the file is now.
---@param link FiletreeOutgoingLink
---@param dest string  where its target is now
---@param ctx { root: string, target_moved?: boolean, moved_to?: fun(path: string): string|nil }
---@return string|nil  nil: it stays
function M.retarget_link(link, dest, ctx)
  local dir = ftpath.parent(link.file)
  local now, _, named = names.relative_target(dir, link.target)
  dest = names.stem(dest)

  -- Modules that were moved as well: they are what the package is asked for.
  local together, others = nil, false
  for _, paths in ipairs(link.import.modules) do
    local new
    for _, path in ipairs(paths) do
      new = new or ctx.moved_to(path)
    end
    local package = new and ftpath.parent(names.stem(new))
    if not package or (together and not pathutil.same(package, together)) then others = true end
    together = together or package
  end
  if together and not pathutil.same(together, dest) then
    if others then return nil end
    dest, ctx = together, vim.tbl_extend("force", ctx, { target_moved = true })
  end

  if pathutil.same(now, dest) then return nil end
  local function leads_somewhere(path)
    return names.is_file(path) or vim.uv.fs_stat(path) ~= nil
  end
  -- A language server was faster, or the target came along another way: the import fits where it is.
  if not ctx.target_moved and not leads_somewhere(dest) and leads_somewhere(now) then return nil end

  return names.dotted(dest, dir, {
    base = (ctx.moved_to(link.import.base) or link.import.base) --[[@as string]],
    package = (not named or names.is_package(dest)) and dest or ftpath.parent(dest),
    named = named,
    root = pathutil.abs(ctx.root),
  })
end

return M
