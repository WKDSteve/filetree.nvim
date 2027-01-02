---@module 'filetree.refs.providers.ts_js'
--- JavaScript/TypeScript module-specifier provider.
---
--- Covers every spelling that carries a specifier: `import x from "…"`,
--- `import "…"`, `export … from "…"`, dynamic `import("…")` and CommonJS
--- `require("…")`, and besides them `require.resolve("…")`,
--- `import.meta.resolve("…")`, the module functions of Jest and Vitest
--- (`jest.mock("…")`, `vi.importActual("…")`) and
--- `new URL("…", import.meta.url)`.
---
--- Two kinds of specifier are resolved:
---
---   * **relative** — `./x`, `../x/y`, resolved against the importing file's
---     directory, then through the usual extension/`index` candidates
---     (`x`, `x.ts`, `x.tsx`, `x.js`, …, `x/index.ts`, …);
---   * **alias** — `@/components/x`, resolved through the `paths`/`baseUrl`
---     map of the nearest `tsconfig.json` / `jsconfig.json` (`extends` chains
---     are followed). Without that step the provider would be close to
---     useless in any modern project, where most imports are aliased.
---
--- Rewrites keep the flavour of the original: an aliased import stays aliased
--- while the destination is still under that alias, a relative one stays
--- relative, an extensionless specifier stays extensionless, and a specifier
--- written with an explicit `.js` (the ESM-on-TypeScript convention) keeps its
--- `.js` even though the file on disk is `.ts`.
---
--- `tsserver` implements `workspace/willRenameFiles`, so when an LSP client
--- already applied a workspace edit this provider stays out of the way (see
--- `refs.prefer_lsp`); it is the fallback for everyone running without it.

local ftpath = require("filetree.util.path")
local pathutil = require("filetree.refs.pathutil")

local M = {}

M.name = "ts_js"

---Files that can hold JS/TS imports.
local EXTENSIONS = { "ts", "tsx", "js", "jsx", "mjs", "cjs", "mts", "cts" }

M.extensions = EXTENSIONS

---Extension candidates tried when resolving an extensionless specifier. Node and TypeScript stop after
---`PLAIN_EXTS` of them, a bundler may go on.
local RESOLVE_EXTS = { ".ts", ".tsx", ".d.ts", ".js", ".jsx", ".mjs", ".cjs", ".mts", ".cts" }
local PLAIN_EXTS = 5

---What an extension that is written out can stand for in TypeScript.
local WRITTEN_FOR = {
  [".js"] = { ".ts", ".tsx", ".d.ts" },
  [".jsx"] = { ".tsx" },
  [".mjs"] = { ".mts" },
  [".cjs"] = { ".cts" },
}

---@internal
---@param p string
---@return string
local function strip_ext(p)
  return (p:gsub("%.d%.ts$", ""):gsub("%.[cm]?[tj]sx?$", ""))
end

-- ── tsconfig / jsconfig alias map ─────────────────────────────────────────────

---@type table<string, { base: string, paths: table<string, string[]> }|false>
local _alias_cache = {}

---@internal
---Strip `//` and `/* */` comments and trailing commas so `vim.json.decode`
---accepts a real-world tsconfig (JSON with comments is the norm there).
---@param raw string
---@return string
local function strip_jsonc(raw)
  local out = raw:gsub("/%*.-%*/", "")
  out = out:gsub("([^:])//[^\n]*", "%1")
  out = out:gsub(",(%s*[%]}])", "%1")
  return out
end

---@internal
---@param file string
---@return table|nil
local function read_config(file)
  local ok_read, raw = pcall(vim.fn.readfile, file)
  if not ok_read or type(raw) ~= "table" then return nil end
  local ok_json, decoded = pcall(vim.json.decode, strip_jsonc(table.concat(raw, "\n")))
  if not ok_json or type(decoded) ~= "table" then return nil end
  return decoded
end

---@internal
---Nearest tsconfig/jsconfig at or above `dir`.
---@param dir string
---@return string|nil
local function find_config(dir)
  return ftpath.find_up({ "tsconfig.json", "jsconfig.json" }, dir, "file")
end

---@internal
---Resolve the alias map of the config at `file`, following `extends`.
---@param file string
---@param depth integer
---@return { base: string, paths: table<string, string[]> }|nil
local function load_alias_map(file, depth)
  if depth > 5 then return nil end
  local cfg = read_config(file)
  if not cfg then return nil end

  local dir = ftpath.parent(file)
  local co = cfg.compilerOptions or {}
  local map = nil

  if type(cfg.extends) == "string" then
    local parent_path = cfg.extends
    if parent_path:sub(1, 1) == "." then
      parent_path = pathutil.abs(dir .. "/" .. parent_path)
      if not parent_path:match("%.json$") then parent_path = parent_path .. ".json" end
      map = load_alias_map(parent_path, depth + 1)
    end
    -- A package-name `extends` ("@tsconfig/node20/tsconfig.json") lives in
    -- node_modules and never carries project-local path aliases, so it is
    -- deliberately not chased.
  end

  if type(co.paths) == "table" then
    -- `paths` are relative to baseUrl when set, and to the config's own
    -- directory otherwise (TS 4.4+ allows paths without baseUrl).
    local base = pathutil.abs(dir .. "/" .. (co.baseUrl or "."))
    map = { base = base, paths = co.paths }
  elseif map and co.baseUrl then
    map = { base = pathutil.abs(dir .. "/" .. co.baseUrl), paths = map.paths }
  end

  return map
end

---@internal
---Alias map governing `file`, or nil when the project has none.
---@param file string
---@return { base: string, paths: table<string, string[]> }|nil
local function alias_map_for(file)
  local dir = ftpath.parent(file)
  local cached = _alias_cache[dir]
  if cached ~= nil then return cached or nil end

  local cfg_file = find_config(dir)
  local map = cfg_file and load_alias_map(cfg_file, 1) or nil
  _alias_cache[dir] = map or false
  return map
end

---Drop the tsconfig cache (config files can change between operations).
function M.reset_cache()
  _alias_cache = {}
end

---@internal
---Every filesystem path an alias specifier could denote.
---@param spec string
---@param file string
---@return string[]
local function alias_candidates(spec, file)
  local map = alias_map_for(file)
  if not map then return {} end

  local out = {}
  for pattern, targets in pairs(map.paths) do
    local prefix, suffix = pattern:match("^(.-)%*(.-)$")
    if prefix then
      if spec:sub(1, #prefix) == prefix and (suffix == "" or spec:sub(-#suffix) == suffix) then
        local captured = spec:sub(#prefix + 1, #spec - #suffix)
        for _, t in ipairs(targets) do
          out[#out + 1] =
            pathutil.abs(map.base .. "/" .. (t:gsub("%*", (captured:gsub("%%", "%%%%")))))
        end
      end
    elseif spec == pattern then
      for _, t in ipairs(targets) do
        out[#out + 1] = pathutil.abs(map.base .. "/" .. t)
      end
    end
  end
  return out
end

---@internal
---Express `new_path` through the same alias `spec` used, when it still lives
---under that alias' target directory.
---@param spec string
---@param file string
---@param new_path string
---@return string|nil
local function alias_retarget(spec, file, new_path)
  local map = alias_map_for(file)
  if not map then return nil end

  for pattern, targets in pairs(map.paths) do
    local prefix, suffix = pattern:match("^(.-)%*(.-)$")
    if prefix and spec:sub(1, #prefix) == prefix then
      for _, t in ipairs(targets) do
        local t_prefix = t:match("^(.-)%*") or t
        local base_dir = pathutil.abs(map.base .. "/" .. t_prefix):gsub("/+$", "")
        if pathutil.under(new_path, base_dir) then
          local rest = pathutil.relative(new_path, base_dir)
          return prefix .. rest .. suffix
        end
      end
    end
  end
  return nil
end

-- ── Specifier scanning ────────────────────────────────────────────────────────

-- A path only when the script itself is the base, which `each_specifier` checks.
local NEW_URL = "new%s+URL%s*%(%s*[\"']"

---@internal
---Walk every module specifier in `text`, calling `fn(col, spec)` with the
---1-based byte column the specifier starts at (inside its quotes) and whether
---something is appended to it (`require("./x" + name)`).
---@param text string
---@param fn fun(col: integer, spec: string, open: boolean)
local function each_specifier(text, fn)
  -- The keyword forms that introduce a specifier. Each pattern ends right
  -- before the opening quote so the column arithmetic below is uniform.
  local leads = {
    "from%s*[\"']",
    "import%s*[\"']",
    "import%s*%(%s*[\"']",
    "require%s*%(%s*[\"']",
    "require%.resolve%s*%(%s*[\"']",
    "import%.meta%.resolve%s*%(%s*[\"']",
    "jest%.%a+%s*%(%s*[\"']",
    "vi%.%a+%s*%(%s*[\"']",
    NEW_URL,
  }
  for _, lead in ipairs(leads) do
    local init = 1
    while true do
      local s, e = text:find(lead, init)
      if not s or not e then break end
      local quote = text:sub(e, e)
      local close = text:find(quote, e + 1, true)
      -- not the end of another name: myrequire(), $require()
      local whole = s == 1 or not text:find("^[%w_$]", s - 1)
      if close then
        local spec = text:sub(e + 1, close - 1)
        if lead == NEW_URL and not text:find("^%s*,%s*import%.meta%.url", close + 1) then
          whole = false
        end
        if whole and spec ~= "" then fn(e + 1, spec, text:find("^%s*%+", close + 1) ~= nil) end
        init = close + 1
      else
        init = e + 1
      end
    end
  end
end

---@internal
---Whether `resolved` (a specifier resolved to a filesystem path, possibly
---without extension) denotes `wanted`. Returns the concrete path it matched.
---@param resolved string
---@param wanted string
---@param is_dir boolean
---@return string? matched
local function resolves_to(resolved, wanted, is_dir)
  if is_dir then
    if pathutil.same(resolved, wanted) or pathutil.under(resolved, wanted) then return resolved end
    return nil
  end
  if pathutil.same(resolved, wanted) then return resolved end

  ---@param base string
  ---@return string?
  local function try(base)
    for _, ext in ipairs(RESOLVE_EXTS) do
      if pathutil.same(base .. ext, wanted) then return base .. ext end
      if pathutil.same(base .. "/index" .. ext, wanted) then return base .. "/index" .. ext end
    end
    return nil
  end

  local hit = try(resolved)
  if hit then return hit end

  -- ESM-on-TypeScript: `./x.js` is the correct specifier for `x.ts`, so a
  -- specifier that already carries an extension still has to be matched
  -- against the other extensions of the same stem.
  local base = strip_ext(resolved)
  if base ~= resolved then return try(base) end
  return nil
end

-- ── A moved file's own imports ────────────────────────────────────────────────

---@internal
---@param path string
---@return boolean
local function on_disk(path)
  return vim.uv.fs_stat(path) ~= nil
end

---@internal
---The files a path without an extension may stand for, `./x.js` for `x.ts` included.
---@param path string
---@return string[]
local function files_of(path)
  local out = { path }
  local function add(base)
    for _, ext in ipairs(RESOLVE_EXTS) do
      out[#out + 1] = base .. ext
      out[#out + 1] = base .. "/index" .. ext
    end
  end
  add(path)
  local stem = strip_ext(path)
  if stem ~= path then add(stem) end
  return out
end

---@internal
---@param path string
---@return boolean
local function leads_somewhere(path)
  for _, file in ipairs(files_of(path)) do
    if on_disk(file) then return true end
  end
  return false
end

---@internal
---Whether a script beside a directory has its name: "./foo" is foo.ts before foo/index.ts.
---@param dir string
---@return boolean
local function has_file_beside(dir)
  for i = 1, PLAIN_EXTS do
    if on_disk(dir .. RESOLVE_EXTS[i]) then return true end
  end
  return false
end

---@internal
---Whether a specifier can only mean a directory: ".", "..", "../", "./x/".
---@param spec string
---@return boolean
local function means_directory(spec)
  return ("/" .. spec):match("/%.?%.?$") ~= nil
end

---Walk the relative imports in one line of a file that was at `from_file` when they were written.
---Packages and aliases do not depend on where the file is.
---@param text string
---@param from_file string
---@param fn fun(col: integer, target: string, found: FiletreeRefOwnImport)
function M.each_own_import(text, from_file, fn)
  each_specifier(text, function(col, spec, open)
    if open and not means_directory(spec) then return end
    -- a backslash starts an escape
    if not (spec .. "/"):match("^%.%.?/") or spec:find("\\", 1, true) then return end
    local resolved = pathutil.abs(ftpath.parent(from_file) .. "/" .. spec)
    local beside = not means_directory(spec) and has_file_beside(resolved)
    fn(col, spec, { resolved = resolved, candidates = files_of(resolved), beside = beside })
  end)
end

---The import `link` of a moved file, written for where the file is now.
---@param link FiletreeOutgoingLink
---@param dest string  where its target is now
---@param ctx { target_moved?: boolean }
---@return string|nil  nil: it stays
function M.retarget_link(link, dest, ctx)
  local spec, dir = link.target, ftpath.parent(link.file)
  local now = pathutil.abs(dir .. "/" .. spec)
  if resolves_to(now, dest, false) then return nil end
  -- A language server was faster, or the target came along another way: the import fits where it is.
  if not ctx.target_moved and not leads_somewhere(dest) and leads_somewhere(now) then return nil end

  -- `dest` is the path as it is written, or a file on disk when the target was moved, too
  if ctx.target_moved and not pathutil.same(dest, link.resolved) then
    local ext = spec:match("(%.[cm]?[tj]sx?)$")
    if ext then
      dest = strip_ext(dest) .. ext
    elseif strip_ext(dest) ~= dest then
      dest = strip_ext(dest)
      if not spec:match("/index$") then dest = dest:gsub("/index$", "") end
    end
  end

  local rel = pathutil.relative(dest, dir)
  if rel:sub(1, 1) == "/" or rel:match("^%a:") then return nil end -- another drive
  if not means_directory(spec) and ("/" .. rel):match("/%.%.?$") then
    -- "." and ".." only mean a directory, "../foo" can be foo.ts beside it
    rel = (rel .. "/../" .. ftpath.basename(dest)):gsub("^%./", "")
  end
  if rel ~= "." and rel ~= ".." and rel:sub(1, 3) ~= "../" then rel = "./" .. rel end
  if spec:sub(-1) == "/" then rel = rel .. "/" end
  if rel:find("[\\\"'`]") then return nil end
  return rel
end

---@internal
---The files a specifier may stand for, the one it means first.
---@param path string   the specifier as a path
---@param spec string
---@param typed boolean  the importing file is TypeScript
---@return string[]
local function in_order(path, spec, typed)
  local out = {}
  local function add(base, from, to)
    for i = from, to do
      out[#out + 1] = base .. RESOLVE_EXTS[i]
    end
  end
  if means_directory(spec) then
    add(path .. "/index", 1, #RESOLVE_EXTS)
    return out
  end
  out[1] = path
  local ext = path:match("%.[cm]?jsx?$")
  for i, other in ipairs(ext and WRITTEN_FOR[ext] or {}) do
    table.insert(out, typed and i or #out + 1, path:sub(1, -#ext - 1) .. other)
  end
  add(path, 1, PLAIN_EXTS)
  add(path .. "/index", 1, PLAIN_EXTS)
  add(path, PLAIN_EXTS + 1, #RESOLVE_EXTS)
  add(path .. "/index", PLAIN_EXTS + 1, #RESOLVE_EXTS)
  return out
end

---@param old_path string
---@param ctx FiletreeRefCtx
---@return FiletreeRefPlan|nil
function M.plan(old_path, ctx)
  local name = ftpath.basename(old_path)
  if name == "" then return nil end

  -- An `index.ts` is imported through its *directory* name, so that is the
  -- string to pre-filter on.
  local stem = strip_ext(name)
  local needle = stem
  if stem == "index" and not ctx.is_dir then needle = ftpath.basename(ftpath.parent(old_path)) end
  if needle == "" then return nil end

  M.reset_cache()

  -- the directory a specifier may name, unless a script beside it has that name
  local dir = ctx.is_dir and old_path or stem == "index" and ftpath.parent(old_path) or nil
  local beside = dir ~= nil and has_file_beside(dir)

  local is_file = {} ---@type table<string, boolean>  asked once per path
  ---@param path string
  ---@return boolean
  local function file_at(path)
    if is_file[path] == nil then
      local stat = vim.uv.fs_stat(path)
      is_file[path] = stat ~= nil and stat.type ~= "directory"
    end
    return is_file[path]
  end

  ---@param path string
  ---@param spec string
  ---@param file string  the importing one
  ---@return string|nil
  local function matches(path, spec, file)
    if ctx.is_dir then
      if
        beside
        and pathutil.same(path, dir --[[@as string]])
        and not means_directory(spec)
      then
        return nil
      end
      return resolves_to(path, old_path, true)
    end
    if not resolves_to(path, old_path, false) then return nil end
    -- "./x.js" with an x.js names that one, whatever TypeScript reads for it
    if not pathutil.same(path, old_path) and file_at(path) then return nil end
    for _, candidate in ipairs(in_order(path, spec, file:match("%.[cm]?tsx?$") ~= nil)) do
      if pathutil.same(candidate, old_path) then return candidate end
      if file_at(candidate) then return nil end
    end
    return nil
  end

  return {
    needles = { needle },
    extensions = EXTENSIONS,

    extract = function(file, lineno, text)
      local refs = {}
      each_specifier(text, function(col, spec, open)
        local kind, matched
        if spec:sub(1, 1) == "." then
          local abs = pathutil.abs(ftpath.parent(file) .. "/" .. spec)
          matched = matches(abs, spec, file)
          kind = "relative"
        else
          for _, cand in ipairs(alias_candidates(spec, file)) do
            matched = matches(cand, spec, file)
            if matched then break end
          end
          kind = "alias"
        end
        if not matched then return end
        -- the start of a path: known only when it leads into the folder
        if
          open and not (ctx.is_dir and (means_directory(spec) or pathutil.under(matched, old_path)))
        then
          return
        end

        refs[#refs + 1] = {
          file = file,
          line = lineno,
          col = col,
          text = text,
          target = spec,
          provider = M.name,
          source = old_path,
          kind = kind,
          resolved = matched,
          display = string.format("%s:%d: %s", ftpath.relative(file), lineno, vim.trim(text)),
        }
      end)
      return refs
    end,

    retarget = function(ref, new_path)
      local dest = new_path
      if ctx.is_dir and ref.resolved then
        dest = pathutil.remap_under(ref.resolved, old_path, new_path)
      end

      -- An explicit extension in the original specifier is kept verbatim: in
      -- ESM-on-TypeScript, `./x.js` is the *correct* way to import `x.ts`, so
      -- rewriting it to the file's real extension would break the import.
      local orig_ext = ref.target:match("(%.[cm]?[tj]sx?)$")
      local had_index = ref.target:match("/index$") ~= nil

      ---@param base string
      ---@return string|nil
      local function shape(base)
        if base:find("[\\\"'`]") then return nil end -- it would end the string
        if orig_ext then return strip_ext(base) .. orig_ext end
        local out = strip_ext(base)
        if not had_index then out = out:gsub("/index$", "") end
        -- "./x/" stays one, unless the new path is no folder
        if ref.target:sub(-1) == "/" and (ctx.is_dir or strip_ext(base) ~= out) then
          out = out .. "/"
        end
        return out
      end

      if ref.kind == "alias" then
        local aliased = alias_retarget(ref.target, ref.file, dest)
        if aliased then return shape(aliased) end
        -- Moved out of every alias root: fall through to a relative specifier
        -- rather than leaving a now-wrong alias behind.
      end

      local rel = pathutil.relative(dest, ftpath.parent(ref.file))
      local out = shape(rel)
      if out and not (out .. "/"):match("^%.%.?/") then out = "./" .. out end
      return out
    end,
  }
end

return M
