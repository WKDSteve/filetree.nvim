-- TESTS/refs_module_names_spec.lua -- which require() and import a rename rewrites, and to what: Lua modules, scripts and
-- renamed folders.
--
--   nvim --clean --headless -u NONE -l TESTS/refs_module_names_spec.lua

local p =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/refs_project.lua")
local t = p.t

p.setup({ providers = { ts_js = true } })

---@param title string
---@param ref { [1]: string, [2]: string, [3]: string }  file, its text, the text wanted
---@param old string
---@param new string
---@param files table<string, string>|nil
local function check(title, ref, old, new, files)
  local all = vim.tbl_extend("force", { [ref[1]] = ref[2] }, files or {})
  if old:match("%.%w+$") then all[old] = all[old] or "" end
  p.project(all)
  p.move({ [old] = new })
  t.eq(title, p.cat(ref[1]), ref[3])
end

local function warned()
  return table.concat(t.said, "\n"):find("could not be rewritten", 1, true) ~= nil
end

-- ── Lua ───────────────────────────────────────────────────────────────────────

local function lua(title, before, want, old, new, files)
  check("lua, " .. title, { "x.lua", before, want }, old, new, files)
end
local B, C = "lua/a/b.lua", "lua/a/c.lua"

lua(
  "inside a string",
  [[map("<cmd>lua require('a.b').run()<CR>")]],
  [[map("<cmd>lua require('a.c').run()<CR>")]],
  B,
  C
)
lua("blanks", "require( 'a.b' )", "require( 'a.c' )", B, C)
lua("no parentheses", 'require"a.b"', 'require"a.c"', B, C)
lua("slashes", 'require("a/b")', 'require("a/c")', B, C)
lua(
  "slashes, a folder",
  'require("a/b/c")',
  'require("z/b/c")',
  "lua/a",
  "lua/z",
  { ["lua/a/b/c.lua"] = "" }
)
lua(
  "one name in the other",
  'require("foo")',
  'require("foo.core")',
  "lua/foo.lua",
  "lua/foo/core.lua"
)
lua("a % in the new name", 'require("a.b")', 'require("a.b%1")', B, "lua/a/b%1.lua")
lua("a $ in the new name", 'require("a.b")', 'require("a.$x-y")', B, "lua/a/$x-y.lua")
lua("a % in the old name", 'require("a.b%1")', 'require("a.c")', "lua/a/b%1.lua", C)
lua(
  "a folder",
  'require("a.b-c.d")',
  'require("z.b-c.d")',
  "lua/a",
  "lua/z",
  { ["lua/a/b-c/d.lua"] = "" }
)

local below = "the string in a line below"
lua(below, 'local x = require(\n  "a.b"\n)', 'local x = require(\n  "a.c"\n)', B, C)
lua(below, 'pcall(require,\n  "a.b")', 'pcall(require,\n  "a.c")', B, C)
lua(below, "require( -- why\n\n  'a.b')", "require( -- why\n\n  'a.c')", B, C)
lua("a string on its own", 'local t = {\n  "a.b",\n}', 'local t = {\n  "a.b",\n}', B, C)
lua("... of another call", 'myrequire(\n  "a.b")', 'myrequire(\n  "a.b")', B, C)

local BESIDE = { ["lua/foo/sub.lua"] = "", ["lua/foo.lua"] = "" }
local both = 'require("foo"); require("foo.sub")'
lua(
  "a file beside a folder",
  both,
  'require("bar"); require("foo.sub")',
  "lua/foo.lua",
  "lua/bar.lua",
  BESIDE
)
lua(
  "a folder beside a file",
  both,
  'require("foo"); require("bar.sub")',
  "lua/foo",
  "lua/bar",
  BESIDE
)

local INIT = "lua/foo/init.lua"
local three = 'require("foo"); require("foo.init"); require("foo.sub")'
lua(
  "init.lua to a file",
  three,
  'require("foo.core"); require("foo.core"); require("foo.sub")',
  INIT,
  "lua/foo/core.lua"
)
lua(
  "init.lua to another",
  three,
  'require("bar"); require("bar.init"); require("foo.sub")',
  INIT,
  "lua/bar/init.lua"
)
lua("a file to init.lua", 'require("foo.core")', 'require("foo")', "lua/foo/core.lua", INIT)
lua("a file to its own init.lua", 'require("foo")', 'require("foo")', "lua/foo.lua", INIT)
lua(
  "an init.lua behind a file",
  'require("foo")',
  'require("foo")',
  INIT,
  "lua/foo/core.lua",
  { ["lua/foo.lua"] = "" }
)

for _, new in ipairs({ "attic/b.lua", "lua/a/b.lua.bak", "lua/a/b.old.lua", "lua/a.old/b.lua" }) do
  lua("no require() can name " .. new, 'require("a.b")', 'require("a.b")', B, new)
  t.eq("... and that is said", warned(), true)
end
lua(
  "no require() can name a folder",
  'require("a.b")',
  'require("a.b")',
  "lua/a",
  "lua/a.old",
  { [B] = "" }
)

for _, text in ipairs({
  'require("a.bc")',
  'require("xa.b")',
  'require("a-b")',
  'require("aXb")',
  'require("x.a.b")',
  'require("a.b" .. suffix)',
  'local s = "a.b"',
  [[requires("a.b")]],
}) do
  lua("another module: " .. text, text, text, B, C)
end
lua(
  "the start of a name",
  'require("a.b." .. name)',
  'require("z.b." .. name)',
  "lua/a",
  "lua/z",
  { [B] = "" }
)

-- ── Scripts ───────────────────────────────────────────────────────────────────

local function import(spec)
  return ('import a from "%s"'):format(spec)
end
local function ts(title, spec, want, old, new, files, ref)
  check(
    "ts, " .. title .. " " .. spec,
    { ref or "x.ts", import(spec), import(want) },
    old,
    new,
    files
  )
end

local written = "the way it is written"
ts(written, "./u.ts", "./v.ts", "u.ts", "v.ts")
ts(written, "./u.js", "./v.js", "u.ts", "v.ts")
ts(written, "./u.js", "./v.js", "u.tsx", "v.tsx")
ts(written, "./u.jsx", "./v.jsx", "u.tsx", "v.tsx")
ts(written, "./u.js", "./lib/v.js", "u.js", "lib/v.js")
ts(written, "./ui/index", "./knob/index", "ui/index.ts", "knob/index.ts")
ts(written, "./ui/index.js", "./knob/index.js", "ui/index.ts", "knob/index.ts")
ts(written, "./ui/index", "./knob", "ui/index.ts", "knob.ts")
ts(written, "./ui/", "./knob/", "ui/index.ts", "knob/index.ts")
ts(written, "./ui/button", "./ui/knob", "ui/button/index.tsx", "ui/knob/index.tsx")
ts(written, "./u", "./.v", "u.ts", ".v.ts")

local other = "another file"
ts(other, "./u.js", "./u.js", "u.ts", "v.ts", { ["u.js"] = "" })
ts(other, "./u.ts", "./u.ts", "u.js", "v.js")
ts(other, "./u.css", "./u.css", "u.ts", "v.ts")
ts(other, "./u/", "./u/", "u.ts", "v.ts", { ["u/index.ts"] = "" })
ts("the .ts beside it", "./u.js", "./u.js", "u.js", "v.js", { ["u.ts"] = "" })
ts("the .tsx beside it", "./u.jsx", "./u.jsx", "u.jsx", "v.jsx", { ["u.tsx"] = "" })
ts("a script means the file itself", "./u.js", "./v.js", "u.js", "v.js", { ["u.ts"] = "" }, "x.js")

local first = "another file comes first"
ts(first, "./foo", "./foo", "foo/index.ts", "bar/index.ts", { ["foo.ts"] = "" })
ts(first, "./foo", "./foo", "foo/index.tsx", "foo/main.tsx", { ["foo.js"] = "" })
ts(first, "./foo", "./foo", "foo.js", "old.js", { ["foo.ts"] = "" })
ts(first, "./foo", "./foo", "foo.tsx", "bar.tsx", { ["foo.ts"] = "" })
ts(first, "./foo", "./foo", "foo/index.js", "foo/old.js", { ["foo/index.ts"] = "" })
ts(
  "it comes first",
  "./foo",
  "./bar",
  "foo.ts",
  "bar.ts",
  { ["foo.js"] = "", ["foo/index.ts"] = "" }
)
ts("the only one", "./foo", "./bar", "foo/index.ts", "bar/index.ts")

for before, want in pairs({
  ['const a = require("./u")'] = 'const a = require("./v")',
  ["require ( './u' ).run()"] = "require ( './v' ).run()",
  ['await import("./u")'] = 'await import("./v")',
  ['import("./u", opts)'] = 'import("./v", opts)',
  ['require("./u" + suffix)'] = 'require("./u" + suffix)',
  ['myrequire("./u")'] = 'myrequire("./u")',
  ['$require("./u")'] = '$require("./u")',
  ['require("./uu")'] = 'require("./uu")',
  ['require.resolve("./u")'] = 'require.resolve("./v")',
  ['import.meta.resolve("./u.js")'] = 'import.meta.resolve("./v.js")',
  ['jest.mock("./u", () => ({}))'] = 'jest.mock("./v", () => ({}))',
  ['await vi.importActual("./u")'] = 'await vi.importActual("./v")',
  ['new URL("./u.js", import.meta.url)'] = 'new URL("./v.js", import.meta.url)',
  ['new URL("./u.js", document.baseURI)'] = 'new URL("./u.js", document.baseURI)',
  ['myjest.mock("./u")'] = 'myjest.mock("./u")',
}) do
  check("js: " .. before, { "x.js", before, want }, "u.js", "v.js")
end
ts("a % in the new name", "./u", "./u%d", "u.ts", "u%d.ts")
ts("special characters", "./[a].b", "./[id]-$x", "[a].b.ts", "[id]-$x.ts")
for _, spec in ipairs({ "./util/x", "./utils", "../util", "util" }) do
  ts("another path", spec, spec, "util.ts", "tool.ts")
end

-- ── A renamed folder ──────────────────────────────────────────────────────────

local UI = { ["ui/a.ts"] = "", ["ui/index.ts"] = "", ["ui/deep/b.js"] = "", ["ui2/a.ts"] = "" }
local function folder(spec, want, new, more)
  ts("a folder", spec, want, "ui", new or "knobs", vim.tbl_extend("force", UI, more or {}))
end
folder("./ui/a", "./knobs/a")
folder("./ui/deep/b", "./knobs/deep/b")
folder("./ui/a", "./lib/ui/a", "lib/ui")
folder("./ui/a.ts", "./knobs/a.ts")
folder("./ui/a.js", "./knobs/a.js")
folder("./ui/index", "./knobs/index")
folder("./ui/index.js", "./knobs/index.js")
folder("./ui/style.css", "./knobs/style.css")
folder("./ui", "./knobs")
folder("./ui/", "./knobs/")
folder("./ui2/a", "./ui2/a")
folder("./ui.css", "./ui.css")
folder("ui/a", "ui/a")
folder("./ui", "./ui", nil, { ["ui.ts"] = "" })
folder("./ui/", "./knobs/", nil, { ["ui.ts"] = "" })
folder("./ui/a", "./knobs/a", nil, { ["ui.ts"] = "" })
folder("./ui", "./knobs", nil, { ["ui.mts"] = "" })
folder("./ui/a", "./ui/a", "it's")
t.eq("... a quote would end the import, and that is said", warned(), true)
check("a folder, the other forms", {
  "src/x.js",
  'const a = require("../ui/a")\nawait import("../ui/a")\nexport * from "../ui/a"',
  'const a = require("../knobs/a")\nawait import("../knobs/a")\nexport * from "../knobs/a"',
}, "ui", "knobs", UI)
check(
  "a folder, the start of a path",
  { "x.js", 'require("./ui/" + name)', 'require("./knobs/" + name)' },
  "ui",
  "knobs",
  UI
)
check(
  "an alias with a % in it",
  { "x.ts", import("@/u%1"), import("@/v") },
  "src/u%1.ts",
  "src/v.ts",
  { ["tsconfig.json"] = '{ "compilerOptions": { "paths": { "@/*": ["src/*"] } } }' }
)

local PY = {
  ["pkg/__init__.py"] = "",
  ["pkg/old/__init__.py"] = "",
  ["pkg/old/a.py"] = "",
  ["pkg/old/deep/b.py"] = "",
  ["pkg/old2/a.py"] = "",
}
local function python(text, want, ref, new)
  check(
    "a python package: " .. text,
    { ref or "x.py", text, want },
    "pkg/old",
    new or "pkg/new",
    PY
  )
end
python("from pkg.old.a import f", "from pkg.new.a import f")
python("from pkg.old import a", "from pkg.new import a")
python("import os, pkg.old.deep.b as b", "import os, pkg.new.deep.b as b")
python("import pkg.old.a", "import pkg.new.a")
python("from pkg.old.a import f", "from lib.a import f", nil, "lib")
python("from .old.a import f", "from .new.a import f", "pkg/x.py")
python("from ..old import a", "from ..new import a", "pkg/sub/x.py")
for _, text in ipairs({ "from pkg.old2.a import f", "import pkg.old2.a, pkg.older" }) do
  python(text, text)
end
python("from .old2.a import f", "from .old2.a import f", "pkg/x.py")
python("from pkg.old.a import f", "from pkg.old.a import f", nil, "pkg/my-old")
t.eq("... no import can name it, and that is said", warned(), true)
local json = "import json\nfrom json import loads\nfrom json.decoder import JSONDecoder"
check("a folder of data", { "x.py", json, json }, "json", "data", { ["json/a.json"] = "" })

p.done()
t.finish("refs_module_names_spec")
