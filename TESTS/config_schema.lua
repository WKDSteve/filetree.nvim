-- Test code: when something here comes back nil -- a `pcall(require, ...)`,
-- a fixture read -- this file must crash and name it. The nil guards LuaLS
-- asks for below would hide the very failure it exists to report.
---@diagnostic disable: need-check-nil
-- config_schema.lua -- the feature-owned config schemas (ERR-50 / ERR-22).
--
-- Three layers:
--   1. `filetree.config.schema` on its own: type unions, ranges, enums, nested
--      records, arrays, the hint on an unknown key.
--   2. Through `config.setup()` / `filetree.setup()`: a typo inside a feature's
--      body, a wrongly-typed or out-of-range value and a non-table body are
--      reported and dropped -- and a legitimate config (including the
--      deprecated per-feature reference options) raises nothing.
--   3. Drift: every feature module exports a SCHEMA, the SCHEMA accepts the
--      module's own defaults (in the module, a sibling DEFAULTS.lua, or
--      `config/DEFAULTS.lua`), and the module reads no option its SCHEMA does
--      not declare.
--
-- Usage (from the repo root):
--   nvim --clean --headless -u NONE -l TESTS/config_schema.lua

-- never the Neovim folders of the person, also when started directly (TESTS/own_dirs.lua)
local own_dirs =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/own_dirs.lua")

local this = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(this, ":p:h:h")
vim.opt.rtp:prepend(root)

-- Same lib.nvim / ui.nvim resolution order as smoke.lua (see the comment there
-- for why each candidate exists).
local function prepend_first(envs, sibling, lazy_name, marker)
  local candidates = {}
  for _, env in ipairs(envs) do
    local v = vim.env[env]
    if v and v ~= "" then candidates[#candidates + 1] = v end
  end
  candidates[#candidates + 1] = vim.fn.fnamemodify(root, ":h") .. "/" .. sibling
  candidates[#candidates + 1] = own_dirs.data .. "/lazy/" .. lazy_name
  for _, candidate in ipairs(candidates) do
    if vim.fn.isdirectory(candidate .. marker) == 1 then
      vim.opt.rtp:prepend(candidate)
      return
    end
  end
end
prepend_first({ "FILETREE_LIB_NVIM", "LIB_NVIM_PATH" }, "lib.nvim", "lib.nvim", "/lua/lib")
prepend_first({ "FILETREE_UI_NVIM", "UI_NVIM_PATH" }, "ui.nvim", "ui.nvim", "/lua/ui")

local passed, failed = 0, 0
local function check(name, ok, detail)
  if ok then
    passed = passed + 1
    print("  ok   " .. name)
  else
    failed = failed + 1
    print("  FAIL " .. name .. (detail and ("  -- " .. detail) or ""))
  end
end
local function eq(name, got, want)
  check(
    name,
    vim.deep_equal(got, want),
    ("got %s, want %s"):format(vim.inspect(got), vim.inspect(want))
  )
end
local function has(name, haystack, needle)
  check(name, haystack:find(needle, 1, true) ~= nil, ("%q not in %q"):format(needle, haystack))
end

local schema = require("filetree.config.schema")
local config = require("filetree.config")
local registry = require("filetree.features")

---Run `schema.check` and return (clean, joined issues).
local function run(body, fields)
  local issues = {}
  local clean = schema.check(body, fields, "f", issues)
  return clean, table.concat(issues, "\n"), issues
end

-- ── 1. the schema engine ─────────────────────────────────────────────────────
do
  local clean, msg = run({ n = "5" }, { n = "number" })
  eq("type mismatch: value dropped", clean, {})
  has(
    "type mismatch: names the option and both types",
    msg,
    "option 'f.n' must be a number, got \"5\""
  )

  clean = run({ k = false, s = "x" }, { k = "keymap", s = "keymap" })
  eq("keymap: a string and `false` are both accepted", clean, { k = false, s = "x" })
  clean, msg = run({ k = true }, { k = "keymap" })
  eq("keymap: `true` is rejected", clean, {})
  has("keymap: message says what is accepted", msg, "a string, a list of strings or false")

  -- `util.bind` hands every keymap field to lib.nvim's registry, which takes a
  -- list of keys too; the schema must not refuse what already works.
  clean = run({ k = { "d", "D" }, e = {} }, { k = "keymap", e = "keymap" })
  eq("keymap: a list of keys is accepted (and copied)", clean, { k = { "d", "D" }, e = {} })
  local list = { "a" }
  local kept = run({ k = list }, { k = "keymap" })
  check("keymap: the accepted list is a copy, not the caller's table", kept.k ~= list)
  clean, msg = run({ k = { "a", 2 } }, { k = "keymap" })
  eq("keymap: a list with a non-string entry is rejected as a whole", clean, {})
  has("keymap: the bad entry is named", msg, "f.k.2")
  clean = run({ k = { a = "x" } }, { k = "keymap" })
  eq("keymap: a map (not a list) is rejected", clean, {})

  clean, msg = run({ n = -1 }, { n = { "number", min = 0 } })
  eq("min: out-of-range number dropped", clean, {})
  has("min: message names the bound", msg, ">= 0")
  clean = run({ n = 0 }, { n = { "number", min = 0 } })
  eq("min: the bound itself is accepted", clean, { n = 0 })
  local _, range_msg = run({ n = 11 }, { n = { "number", min = 0, max = 10 } })
  has("min+max: message names both bounds", range_msg, "between 0 and 10")

  clean = run({ a = 0 / 0, b = math.huge, c = -math.huge }, {
    a = "number",
    b = "number",
    c = "number",
  })
  eq("NaN and +-inf never pass a number spec", clean, {})

  clean, msg = run({ m = "permenant" }, { m = { "string", enum = { "trash", "permanent" } } })
  eq("enum: unknown member dropped", clean, {})
  has("enum: message lists the members", msg, [[one of "trash", "permanent"]])
  clean = run({ b = false, s = "auto" }, {
    b = { "string|false", enum = { "auto" } },
    s = { "string|false", enum = { "auto" } },
  })
  eq(
    "enum in a `string|false` union: `false` passes, the enum still binds strings",
    clean,
    { b = false, s = "auto" }
  )

  clean, msg = run({ confrim = true, confirm = true }, { confirm = "boolean" })
  eq("unknown key: dropped, the known one kept", clean, { confirm = true })
  has("unknown key: did-you-mean hint", msg, "did you mean 'f.confirm'")

  clean = run({ enabled = true, autocmds_enabled = false }, {})
  eq(
    "universal keys are accepted without being declared",
    clean,
    { enabled = true, autocmds_enabled = false }
  )
  local _, typed_msg = run({ enabled = "yes" }, {})
  has("universal keys are typed too", typed_msg, "option 'f.enabled' must be a boolean")

  local rec = { "table", fields = { text = "string", hl = "string" } }
  clean, msg = run({ sign = { text = "+", hl = 3, typo = 1 } }, { sign = rec })
  eq("record: bad field and unknown field dropped, good one kept", clean, { sign = { text = "+" } })
  has("record: nested path in the message", msg, "f.sign.hl")
  has("record: unknown nested key reported with its path", msg, "f.sign.typo")

  clean = run({ l = { "a", "b" } }, { l = { "table", of = "string" } })
  eq("array of strings accepted", clean, { l = { "a", "b" } })
  clean, msg = run({ l = { "a", 2 } }, { l = { "table", of = "string" } })
  eq("array with one bad element: the whole table falls back to the default", clean, {})
  has("array: the bad element is named", msg, "f.l.2")
  clean = run({ l = false }, { l = { "table|false", of = "string" } })
  eq("`table|false`: false accepted", clean, { l = false })

  local body = { n = "x" }
  run(body, { n = "number" })
  eq("check() does not mutate its input", body, { n = "x" })
end

-- ── the options of the own tree: `native` ────────────────────────────────────
do
  local function joined()
    return table.concat(config.issues(), "\n")
  end

  config.setup({ native = { widht = 40, height = 9 } })
  has("native: a typo is reported with a hint", joined(), "did you mean 'native.width'")
  eq("native: the rest still counts", config.get().native, { height = 9 })

  config.setup({ native = { width = "40", watch = false } })
  has("native: a wrong type is reported", joined(), "option 'native.width' must be a number")
  eq("native: ... and dropped, so the default applies", config.get().native, { watch = false })

  config.setup({ native = { position = "lef" } })
  has("native: a position there is not", joined(), [["left", "right", "top"]])
  config.setup({ native = { ai = { enabled = true, keys = { aks = "x" } } } })
  has("native: a typo in a nested table", joined(), "did you mean 'native.ai.keys.ask'")
  eq("native: ... and the rest of it stays", config.get().native.ai, { enabled = true, keys = {} })
  config.setup({ native = false })
  has("native: no table at all", joined(), "option 'native' must be a table, got false")

  local every = {
    position = "float",
    width = 40,
    height = 9,
    hijack_netrw = false,
    group_empty_dirs = false,
    icons = false,
    max_entries = 0,
    watch = false,
    search_max = 50,
    view_bar = false,
    name_float = false,
    ai = {
      enabled = true,
      provider = "p",
      model = "m",
      timeout_ms = 1000,
      max_paths = 10,
      keys = { ask = false, listen = "gl" },
      button = false,
      record = { tool = "sox", device = "d", silence = 1.5, max_seconds = 9 },
    },
    width_key = false,
    expand_all_max = 5,
    sticky_parents = false,
    fs = { helper = false },
    sparse_checkout = { enabled = false, icon = "x", key = false, max_kb = 10 },
    views = { "files", { "buffers" }, { name = "work", title = "W", icon = "w", "buffers", "git" } },
  }
  config.setup({ native = vim.deepcopy(every) })
  eq("native: every option passes without a message", config.issues(), {})
  eq("native: ... and arrives as it was written", config.get().native, every)
  config.setup({ native = { fs = { helper = "auto" }, sticky_parents = 0 } })
  eq("native: the other forms of an option", config.issues(), {})

  -- drift: the annotated options, the schema and the table above name the same fields
  local function annotated(file, class)
    local names, inside = {}, false
    for _, line in ipairs(vim.fn.readfile(root .. "/lua/filetree/native/" .. file)) do
      if line:find("^%-%-%-@class ") then
        inside = line:match("^%-%-%-@class ([%w%.]+)") == class
      elseif not line:find("^%-%-%-") then
        inside = false
      end
      local name = inside and line:match("^%-%-%-@field ([%w_]+)%??")
      if name then names[#names + 1] = name end
    end
    table.sort(names)
    return names
  end
  local function keys_of(tbl)
    local names = vim.tbl_keys(tbl)
    table.sort(names)
    return names
  end
  local fields = require("filetree.native.schema")
  for _, case in ipairs({
    { "init.lua", "Filetree.Native.Opts", fields, every },
    { "ai/init.lua", "Filetree.Ai.Opts", fields.ai.fields, every.ai },
    { "ai/record.lua", "Filetree.Ai.RecordOpts", fields.ai.fields.record.fields, every.ai.record },
    {
      "sparse/init.lua",
      "Filetree.Sparse.Opts",
      fields.sparse_checkout.fields,
      every.sparse_checkout,
    },
  }) do
    local names = annotated(case[1], case[2])
    check(case[2] .. ": its annotation is found", #names > 0)
    eq(case[2] .. ": the schema has exactly these fields", keys_of(case[3]), names)
    eq(case[2] .. ": ... and the test sets each", keys_of(case[4]), names)
  end
  local native = require("filetree.native")
  native.setup({})
  local issues = {}
  schema.check_native(native.options(), issues)
  eq("native: its own defaults pass", issues, {})
  config.setup({})
end

-- ── 2. through config.setup() / filetree.setup() ─────────────────────────────
do
  local function joined()
    return table.concat(config.issues(), "\n")
  end

  config.setup({ features = { trash = { confrim = false } } })
  has(
    "typo inside a feature body: reported with a hint",
    joined(),
    "did you mean 'features.trash.confirm'"
  )
  eq("typo inside a feature body: not merged", config.get().features.trash.confrim, nil)

  config.setup({ features = { trash = { max_history = "50" } } })
  has(
    "wrongly-typed value: reported",
    joined(),
    "option 'features.trash.max_history' must be a number"
  )
  eq(
    "wrongly-typed value: dropped, the feature default applies",
    config.get().features.trash.max_history,
    nil
  )

  config.setup({ features = { trash = { max_history = -5 } } })
  has("out-of-range value: reported", joined(), "features.trash.max_history' must be a number >= 0")

  config.setup({ features = { trash = { mode = "permenant" } } })
  has("enum typo: reported", joined(), [[one of "trash", "permanent"]])
  eq("enum typo: dropped", config.get().features.trash.mode, nil)

  config.setup({ features = { trash = true } })
  has(
    "non-table feature body: reported",
    joined(),
    "option 'features.trash' must be a table, got true"
  )
  eq("non-table feature body: dropped", config.get().features.trash, nil)

  config.setup({ features = { layout_guard = true } })
  has(
    "non-table body of a centrally-declared feature: reported",
    joined(),
    "option 'features.layout_guard' must be a table"
  )

  config.setup({ features = { cwd_mode = { indicator = { labels = { lcok = "X" } } } } })
  has(
    "cwd_mode: a typo'd mode name inside indicator.labels is reported",
    joined(),
    "features.cwd_mode.indicator.labels.lcok"
  )
  config.setup({ features = { cwd_mode = { mode = "prject" } } })
  has("cwd_mode: an unknown mode is reported", joined(), [[one of "follow", "project"]])
  config.setup({
    features = {
      cwd_mode = { cycle = { "follow", "lock" }, scope = "tab", indicator = { style = "short" } },
    },
  })
  eq("cwd_mode: a legitimate configuration raises no issue", config.issues(), {})

  -- Regression: the six bodies `config/DEFAULTS.lua` declares centrally used to
  -- be checked against a second key list that had drifted -- `current_hl.icon`,
  -- a documented option the module reads, was rejected as unknown and dropped.
  config.setup({ features = { current_hl = { enabled = true, icon = "▸", icon_hl = "Special" } } })
  eq("current_hl.icon / icon_hl are accepted", config.issues(), {})
  eq("current_hl.icon reaches the active config", config.get().features.current_hl.icon, "▸")
  config.setup({ features = { cwd_sync = { debounce_ms = -1 }, safety = { max_backups = "many" } } })
  has(
    "centrally-declared body: out-of-range value reported",
    joined(),
    "features.cwd_sync.debounce_ms' must be a number >= 0"
  )
  has(
    "centrally-declared body: wrong type reported",
    joined(),
    "option 'features.safety.max_backups' must be a number"
  )
  eq(
    "centrally-declared body: rejected value falls back to the DEFAULTS.lua one",
    config.get().features.cwd_sync.debounce_ms,
    150
  )

  config.setup({ features = { trash = { keymap = { "d", "D" }, keymap_undo = false } } })
  eq("a list of keys on a keymap field raises no issue", config.issues(), {})
  eq("...and reaches the active config", config.get().features.trash.keymap, { "d", "D" })
  config.setup({ features = { path_copy = { keymap_abs = { "[a", "y" } } } })
  eq("path_copy.keymap_abs keeps its list form", config.issues(), {})

  -- The line count is synchronous, so its size limit is capped.
  config.setup({ features = { node_info = { max_lines_size = 1e12 } } })
  has(
    "node_info.max_lines_size above the cap is reported",
    joined(),
    "features.node_info.max_lines_size' must be a number between 1 and"
  )
  config.setup({ features = { node_info = { max_lines_size = 10 * 1024 * 1024 } } })
  eq("node_info.max_lines_size within the cap is accepted", config.issues(), {})

  -- A legitimate, generous configuration raises nothing.
  config.setup({
    features = {
      trash = {
        enabled = true,
        mode = "permanent",
        confirm = false,
        keymap = "d",
        keymap_undo = false,
        max_history = 0,
      },
      copy_move = { enabled = true, keymaps = { copy = "c", clear = false }, confirm = false },
      smart_create = { notify_level = "off", auto_init_lua = true },
      create_from_template = { prefer = "builtin", template_dir = "/tmp/t" },
      link_create = { keymap = "gl" },
      open_replace = { keymap_swap = false },
    },
  })
  eq("a legitimate configuration raises no issue", config.issues(), {})

  -- The deprecated per-feature reference options are still a real, migrated
  -- part of the config: the schema must not swallow them as "unknown".
  config.setup({
    features = {
      smart_rename = {
        check_markdown_refs = false,
        refs_picker_prefer = "quickfix",
        update_references = false,
      },
    },
  })
  eq("deprecated reference options are accepted", config.issues(), {})
  eq("deprecated reference options still migrate into `refs`", config.get().refs.on_rename, "off")
  eq("deprecated `refs_picker_prefer` migrates too", config.get().refs.picker, "quickfix")
  eq("deprecated `update_references = false` switches the code providers off", {
    config.get().refs.providers.lua,
    config.get().refs.providers.python,
    config.get().refs.providers.ts_js,
    config.get().refs.providers.c,
    config.get().refs.providers.go,
  }, { false, false, false, false, false })

  -- An explicit `refs` setting wins over the deprecated option, per field.
  config.setup({
    refs = { on_rename = "ask", providers = { lua = true } },
    features = { smart_rename = { check_markdown_refs = false, update_references = false } },
  })
  eq("an explicit refs.on_rename beats the deprecated option", config.get().refs.on_rename, "ask")
  eq(
    "an explicit refs.providers.lua beats the deprecated option",
    config.get().refs.providers.lua,
    true
  )
  eq(
    "...while the providers the user left alone are migrated",
    config.get().refs.providers.python,
    false
  )

  -- End to end: filetree.setup() survives a non-table body (it used to die at
  -- `fcfg.enabled = true` on a boolean).
  local ft = require("filetree")
  ft.register_adapter(setmetatable({
    name = "schema-stub",
    is_available = function()
      return true
    end,
  }, {
    __index = function()
      return function()
        return false
      end
    end,
  }))
  local ok =
    pcall(ft.setup, { adapter = "schema-stub", features = { trash = true, size_info = "yes" } })
  check("filetree.setup() survives non-table feature bodies", ok and ft.is_initialized())
  config.setup({})
end

-- ── 3. drift ─────────────────────────────────────────────────────────────────

---Identifiers a module legitimately reads off something named `cfg`/`config`
---that is not its option table.
local NOT_OPTIONS = {
  breadcrumbs = { relative = true }, -- a window's `relative`, not an option
  layout_guard = { relative = true }, -- likewise
}

---Every option name a SCHEMA declares, at any depth: a module often reads a
---nested record through a local (`ind.hl`, `keymaps.copy`), which a scan of
---identifiers cannot tell from a top-level read.
---@param fields table
---@param out table<string, boolean>
---@return table<string, boolean>
local function flatten(fields, out)
  for key, spec in pairs(fields) do
    out[key] = true
    if type(spec) == "table" then
      if spec.fields then flatten(spec.fields, out) end
      if type(spec.of) == "table" and spec.of.fields then flatten(spec.of.fields, out) end
    end
  end
  return out
end

local function read_file(path)
  local f = assert(io.open(path, "rb"))
  local text = f:read("*a")
  f:close()
  return text
end

---The literal table after `local <name> = {`, evaluated; nil when the module
---does not define its defaults as a literal.
local function literal_defaults(src, name)
  local start = src:find("\nlocal " .. name .. " = {\n", 1, true)
  if not start then return nil end
  local body_start = src:find("{", start, true)
  local finish = src:find("\n}\n", body_start, true)
  local chunk = src:sub(body_start, finish + 1)
  local fn, err = load("return " .. chunk, "=defaults")
  assert(fn, "cannot evaluate " .. name .. " literal: " .. tostring(err))
  return fn()
end

for name, info in pairs(registry.FEATURES) do
  local path = root .. "/lua/" .. info.mod:gsub("%.", "/") .. "/init.lua"
  local src = read_file(path)
  local mod = require(info.mod)

  do
    check(name .. ": exports a SCHEMA", type(mod.SCHEMA) == "table")
    if type(mod.SCHEMA) == "table" then
      local declared = flatten(mod.SCHEMA, { enabled = true, autocmds_enabled = true })

      -- The SCHEMA accepts the module's own defaults: a literal in the module,
      -- or a sibling DEFAULTS.lua.
      local sources =
        { _cfg = literal_defaults(src, "_cfg"), DEFAULTS = literal_defaults(src, "DEFAULTS") }
      sources["config/DEFAULTS.lua"] = require("filetree.config.DEFAULTS").features[name]
      local ok_file, from_file = pcall(require, info.mod .. ".DEFAULTS")
      if ok_file then sources["DEFAULTS.lua"] = from_file end
      for literal, defaults in pairs(sources) do
        do
          local issues = {}
          schema.check(defaults, mod.SCHEMA, "features." .. name, issues)
          check(
            name .. ": SCHEMA accepts the module's own `" .. literal .. "` defaults",
            #issues == 0,
            table.concat(issues, "; ")
          )
        end
      end

      -- The module reads no option its SCHEMA does not declare.
      local undeclared = {}
      for line in (src .. "\n"):gmatch("(.-)\n") do
        if not line:match("^%s*%-%-") then
          local code = line:gsub("%-%-.*$", "")
          for _, pat in ipairs({
            "%f[%w_]_cfg%.([%a_][%w_]*)",
            "%f[%w_]config%.([%a_][%w_]*)",
            "%f[%w_]cfg%.([%a_][%w_]*)",
            'field%s*=%s*"([%w_]+)"',
          }) do
            for key in code:gmatch(pat) do
              local ignored = NOT_OPTIONS[name] and NOT_OPTIONS[name][key]
              if not declared[key] and not ignored and key ~= "_prefix" then
                undeclared[key] = true
              end
            end
          end
        end
      end
      local list = vim.tbl_keys(undeclared)
      table.sort(list)
      check(
        name .. ": reads no option its SCHEMA does not declare",
        #list == 0,
        table.concat(list, ", ")
      )
    end
  end
end

print(("\nfiletree.nvim config_schema: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
  vim.cmd("cq")
else
  vim.cmd("qa!")
end
