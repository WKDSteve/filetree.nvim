-- TESTS/refs_delete_code_spec.lua -- the code files that still refer to a file about to be deleted are named, not changed.
--
--   nvim --clean --headless -u NONE -l TESTS/refs_delete_code_spec.lua

local p =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/refs_project.lua")
local t = p.t

p.setup({ on_delete = "ask", providers = { ts_js = true } })

---What the search before a delete of `rel` finds.
---@param rel string
---@param files table<string, string>
---@return string[] staying, integer marked
local function delete(rel, files)
  p.project(files)
  local staying, marked
  p.refs.for_delete({ t.path("p/" .. rel) }, nil, function(refs, _, _, names)
    staying, marked = names, #refs
  end)
  local function answered()
    return staying ~= nil
  end
  assert(vim.wait(10000, answered, 5), "no answer")
  table.sort(staying)
  for name, text in pairs(files) do
    if p.cat(name) ~= text then t.eq("unchanged: " .. name, p.cat(name), text) end
  end
  return staying, marked
end

---@param title string
---@param rel string
---@param files table<string, string>
---@param want string[]
local function check(title, rel, files, want)
  files = vim.tbl_extend("force", { [rel] = "" }, files)
  t.eq(title, (delete(rel, files)), want)
end

local word = "the word alone is no reference: "
check(word .. "lua", "lua/config.lua", { ["x.lua"] = 'local config = require("other.config")' }, {})
check(word .. "ts", "util.ts", { ["x.ts"] = 'import a from "./utilities"' }, {})
check(word .. "python", "u.py", { ["x.py"] = "sum = 1" }, {})

for _, text in ipairs({
  "from . import u",
  "from .u import f",
  "from . import (\n  a,\n  u,\n)",
  "from p import u",
  "import p.u",
}) do
  check(
    "python: " .. text,
    "src/p/u.py",
    { ["src/p/x.py"] = text, ["src/p/a.py"] = "" },
    { "src/p/x.py" }
  )
end
for _, text in ipairs({ "from . import a, uu", "from .a import u", "from .uu import f" }) do
  check(
    "python, another module: " .. text,
    "src/p/u.py",
    { ["src/p/x.py"] = text, ["src/p/a.py"] = "" },
    {}
  )
end

check("the files are named", "lua/a/b.lua", {
  ["x.lua"] = 'require("a.b")\nrequire("a.b")',
  ["y.lua"] = "-- a.b",
  ["z.lua"] = 'require"a/b"',
}, { "x.lua", "z.lua" })
check("ts", "u.ts", { ["x.ts"] = 'import a from "./u"' }, { "x.ts" })
check(
  "files in a deleted folder go with it",
  "pkg/u.py",
  { ["pkg/a.py"] = "from .u import f", ["x.py"] = "import pkg.u" },
  { "pkg/a.py", "x.py" }
)
t.eq("... and are not named", (delete("pkg", {
  ["pkg/__init__.py"] = "",
  ["pkg/u.py"] = "",
  ["pkg/a.py"] = "from pkg.u import f",
  ["x.py"] = "import pkg.u",
})), { "x.py" })

local staying, marked = delete("u.md", { ["u.md"] = "", ["x.md"] = "[u](u.md)" })
t.eq("a link that is marked as broken is not among them", { staying, marked }, { {}, 1 })

p.done()
t.finish("refs_delete_code_spec")
