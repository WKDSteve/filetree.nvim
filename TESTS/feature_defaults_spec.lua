-- TESTS/feature_defaults_spec.lua -- what the documentation says about a feature being on or off by default is what
-- `setup()` does. `close_on_open` and six others were described as opt-in while nothing kept them off, so a reader who
-- wanted one turned on what was on, and one who was bothered by it did not look there. Compared with the running
-- plugin, in both directions:
--   * docs/FEATURES/*.md: the "(opt-in)" of a heading, "Off by default", `enabled` (default ...)
--   * docs/configuration.md: `enabled = ..., -- default: on|off`
--   * lua/filetree/@types/config.lua and the header of each feature module: the default of `enabled`
--   * anywhere in the docs, the help and the comments: "opt-in feature `x`", "`x` (opt-in)"
--   * the two hand-written lists of what is off (`:help filetree-default-disabled`, lua/filetree/init.lua) and `opt_in`
--     in the key catalog
--
--   nvim --clean --headless -u NONE -l TESTS/feature_defaults_spec.lua

-- never the Neovim folders of the person, also when started directly (TESTS/own_dirs.lua)
local own_dirs =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/own_dirs.lua")

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local root = vim.fs.dirname(here)
vim.opt.rtp:prepend(root)
for _, dep in ipairs({ { "LIB_NVIM_DIR", "lib.nvim" }, { "UI_NVIM_DIR", "ui.nvim" } }) do
  for _, dir in ipairs({
    vim.env[dep[1]] or "",
    vim.fs.dirname(root) .. "/" .. dep[2],
    own_dirs.data .. "/lazy/" .. dep[2],
  }) do
    if dir ~= "" and vim.fn.isdirectory(dir .. "/lua") == 1 then
      vim.opt.rtp:prepend(dir)
      break
    end
  end
end

local failed, checked = 0, 0
local function check(name, ok, detail)
  print(("  %s %s%s"):format(ok and "ok  " or "FAIL", name, ok and "" or ("  — " .. detail)))
  failed = failed + (ok and 0 or 1)
end

---@param rel string
---@return string
local function read(rel)
  local f = assert(io.open(root .. "/" .. rel, "rb"))
  local text = f:read("*a"):gsub("\r\n", "\n")
  f:close()
  return text
end

-- ── what the plugin does ──────────────────────────────────────────────────────
local filetree = require("filetree")
local FEATURES = require("filetree.features").FEATURES
filetree.setup({ adapter = "native", deps_popup = false })
---@type table<string, boolean>
local on = {}
local off_names = {}
for name in pairs(FEATURES) do
  on[name] = filetree.is_feature_enabled(name)
  if not on[name] then off_names[#off_names + 1] = name end
end
table.sort(off_names)
check(
  "some features are off by default, most are on",
  #off_names > 0 and #off_names < 20,
  #off_names .. " are off"
)

---The contradictions found so far, one line each.
local wrong = {}
---@param where string
---@param name string
---@param says_on boolean
local function says(where, name, says_on)
  checked = checked + 1
  if on[name] ~= says_on then
    local line = ("%s: `%s` is said to be %s by default, it is %s"):format(
      where,
      name,
      says_on and "on" or "off",
      on[name] and "on" or "off"
    )
    if not vim.tbl_contains(wrong, line) then wrong[#wrong + 1] = line end
  end
end
---@param name string of the check
local function done(name)
  check(name, #wrong == 0, table.concat(wrong, "\n       "))
  check(
    "... and there was something to compare",
    checked > 0,
    "nothing was found: did the wording change?"
  )
  wrong, checked = {}, 0
end

-- ── docs/FEATURES ─────────────────────────────────────────────────────────────
---Features whose section says that they are off.
local told_off = {}
for path in vim.fs.dir(root .. "/docs/FEATURES") do
  if path:sub(-3) == ".md" then
    for section in ("\n" .. read("docs/FEATURES/" .. path)):gsub("\n## ", "\0"):gmatch("%z([^%z]*)") do
      local name = section:match("%*%*Module:%*%*[^\n]-features/[%w_]+/([%w_]+)/")
      if name and FEATURES[name] then
        local where = ("docs/FEATURES/%s, %s"):format(path, section:match("^[^\n]*"))
        local flat = section:gsub("%s+", " ")
        local off = section:match("^[^\n]*%(opt%-in%)") ~= nil
          or flat:find("Off by default", 1, true) ~= nil
          or flat:find(" off by default.", 1, true) ~= nil
        if off then
          told_off[name] = true
          says(where, name, false)
        end
        local default = flat:match("enabled`[^%a]*default[ %*`]*(%a+)")
        if default == "true" or default == "false" then
          told_off[name] = told_off[name] or default == "false"
          says(where .. " (Config)", name, default == "true")
        end
      end
    end
  end
end
for _, name in ipairs(off_names) do
  if not told_off[name] then
    wrong[#wrong + 1] = ("docs/FEATURES: no section says that `%s` is off by default"):format(name)
  end
end
done("docs/FEATURES says what is on and off by default")

-- ── docs/configuration.md ─────────────────────────────────────────────────────
for name, value in
  read("docs/configuration.md"):gmatch("\n    ([%w_]+) = {\n%s*enabled%s*= (%a+),[^\n]*default: ")
do
  if FEATURES[name] then says("docs/configuration.md", name, value == "true") end
end
done("docs/configuration.md")

-- ── the types and the module headers ──────────────────────────────────────────
local types = read("lua/filetree/@types/config.lua")
for name, info in pairs(FEATURES) do
  local class = types:match("%-%-%-@field " .. name .. "%s+(Filetree[%w_]+)%?")
  local body = class and types:match("%-%-%-@class " .. class .. "\n(.-)\n%f[^\n]\n")
  local default = body and body:match("%-%-%-@field enabled[^\n]-[Dd]efault (%a+)")
  if default == "true" or default == "false" then
    says("@types/config.lua, " .. class, name, default == "true")
  end
  local file = "lua/" .. info.mod:gsub("%.", "/")
  file = vim.uv.fs_stat(root .. "/" .. file .. ".lua") and file .. ".lua" or file .. "/init.lua"
  local header = read(file):match("^(.-)\nlocal ") or ""
  local said = header:match("\n%-%-%-%s+enabled%s[^\n]-%(default (%a+)%)")
  if said then says(file, name, said == "true") end
  if header:find("opt%-in via `enabled`") then says(file, name, false) end
end
for name in types:gmatch("%-%- ── ([%w_]+) %(opt%-in%)") do
  if FEATURES[name] then says("@types/config.lua, heading", name, false) end
end
done("the types and the module headers")

-- ── running text ──────────────────────────────────────────────────────────────
local files = { "README.md", "doc/filetree.txt" }
for _, dir in ipairs({ "docs", "lua" }) do
  for rel, kind in vim.fs.dir(root .. "/" .. dir, { depth = 12 }) do
    if kind == "file" and (rel:sub(-3) == ".md" or rel:sub(-4) == ".lua") then
      files[#files + 1] = dir .. "/" .. rel
    end
  end
end
table.sort(files)
for _, rel in ipairs(files) do
  local text = read(rel)
  -- one line per paragraph or comment block, so that a sentence broken over two lines is still found
  local flat = text:gsub("\n%s*%-%-%-? ?", " "):gsub("%s+", " ")
  -- only the words around each "opt-in": every name against every whole file took six seconds
  local at = flat:find("opt-in", 1, true)
  while at do
    local near = " " .. flat:sub(math.max(1, at - 60), at + 60) .. " "
    for name in pairs(FEATURES) do
      if near:find(name, 1, true) then
        -- a name that is also an English word (`move`) counts only as code
        local n = (name:find("_", 1, true) and "%f[%w_]" or "[%*`]") .. name .. "%f[^%w_][%*`]*"
        if
          near:find("opt%-in feature [%*`]*" .. n)
          or near:find("opt%-in [%*`]+" .. n)
          or near:find(n .. ",? %(?opt%-in")
          or near:find(n .. " is opt%-in")
          or near:find(n .. " is %a+ opt%-in")
        then
          says(rel, name, false)
        end
      end
    end
    at = flat:find("opt-in", at + 1, true)
  end
  -- a row of a table: | key | feature | ... opt-in feature ... |
  for row in text:gmatch("\n(|[^\n]*opt%-in feature[^\n]*)") do
    local name = row:match("| `?([%w_]+)`? |")
    if name and FEATURES[name] then says(rel .. " (table)", name, false) end
  end
end
done("the running text of docs, help and comments")

-- ── the lists of what is off ──────────────────────────────────────────────────
---@param text string|nil
---@param pattern string
---@return string[]
local function names_in(text, pattern)
  local out = {}
  for name in (text or ""):gmatch(pattern) do
    out[#out + 1] = name
  end
  table.sort(out)
  return out
end
local function same(where, got)
  check(
    where .. " lists exactly the features that are off",
    vim.deep_equal(got, off_names),
    ("listed: %s; off: %s"):format(table.concat(got, " "), table.concat(off_names, " "))
  )
end
same(
  ":help filetree-default-disabled",
  names_in(
    read("doc/filetree.txt"):match("%*filetree%-default%-disabled%*\n(.-)\nEverything else"),
    "\n  ([%l_]+) +%u"
  )
)
same(
  "the comment above DEFAULT_DISABLED",
  names_in(
    read("lua/filetree/init.lua"):match("Default%-disabled features(.-)\nlocal DEFAULT_DISABLED"),
    "\n%-%-   ([%l_]+) +%u"
  )
)

for _, group in pairs(require("filetree.bindings.keymaps")) do
  for _, key in ipairs(type(group) == "table" and group or {}) do
    if key.opt_in ~= nil or (key.feature and on[key.feature] == false) then
      says("bindings/keymaps.lua, " .. tostring(key.lhs), key.feature, not key.opt_in)
    end
  end
end
done("`opt_in` in the key catalog")

os.exit(failed == 0 and 0 or 1)
