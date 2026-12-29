-- TESTS/refs_moved_outside_spec.lua -- `:Filetree refs moved` after a move in a shell, and `refs.scan.ignore`.
--
--   nvim --clean --headless -u NONE -l TESTS/refs_moved_outside_spec.lua

local p =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/refs_project.lua")
local t = p.t

local function setup(scan)
  p.setup({
    providers = { ts_js = true },
    outgoing_links = { enabled = true },
    scan = vim.tbl_extend("force", { root = "cwd" }, scan or {}),
  })
end
setup()

---Rename on disk, then tell the engine.
---@return integer applied
local function moved(old, new, keep)
  if not keep then
    vim.fn.mkdir(vim.fs.dirname(t.path("p/" .. new)), "p")
    assert(vim.uv.fs_rename(t.path("p/" .. old), t.path("p/" .. new)))
  end
  local applied
  p.refs.moved(t.path("p/" .. old), t.path("p/" .. new), function(n)
    applied = n
  end)
  local function ended()
    return applied ~= nil
  end
  assert(vim.wait(10000, ended, 5), "it did not end")
  return applied
end

p.project({
  ["src/a.ts"] = 'import y from "./y"',
  ["src/y.ts"] = "",
  ["x.ts"] = 'import a from "./src/a"',
  ["readme.md"] = "[a](src/a.ts)",
})
t.eq("a file: three references", moved("src/a.ts", "lib/a.ts"), 3)
t.eq("... in a script", p.cat("x.ts"), 'import a from "./lib/a"')
t.eq("... in a document", p.cat("readme.md"), "[a](lib/a.ts)")
t.eq("... its own import", p.cat("lib/a.ts"), 'import y from "../src/y"')

p.project({
  ["pkg/__init__.py"] = "",
  ["pkg/old/__init__.py"] = "",
  ["pkg/old/a.py"] = "from .b import f",
  ["pkg/old/b.py"] = "",
  ["x.py"] = "from pkg.old.a import f\nfrom pkg import old",
  ["ui/a.ts"] = "",
  ["x.ts"] = 'import a from "./ui/a"',
})
moved("pkg/old", "pkg/new")
t.eq("a python package", p.cat("x.py"), "from pkg.new.a import f\nfrom pkg import new as old")
t.eq("... imports inside of it stay", p.cat("pkg/new/a.py"), "from .b import f")
moved("ui", "knobs")
t.eq("a folder of scripts", p.cat("x.ts"), 'import a from "./knobs/a"')

t.said = {}
t.eq("still there: nothing happens", moved("x.ts", "x.py", true), 0)
t.eq("... and why", t.heard("is still there"), true)
t.eq("nothing at the new place", moved("gone.ts", "nowhere.ts", true), 0)
t.eq("... and why", t.heard("there is nothing at"), true)

-- ── refs.scan.ignore ──────────────────────────────────────────────────────────

local REF, NEW = 'require("a.b")', 'require("a.c")'
local FILES = {
  ["lua/a/b.lua"] = "",
  ["x.lua"] = REF,
  ["third/x.lua"] = REF,
  ["lua/third/x.lua"] = REF,
  ["docs/old/x.lua"] = REF,
  ["lua/docs/old/x.lua"] = REF,
  ["x.min.lua"] = REF,
}
---The files that were rewritten.
local function rewritten(ignore)
  setup({ ignore = ignore })
  p.project(FILES)
  p.move({ ["lua/a/b.lua"] = "lua/a/c.lua" })
  local out = {}
  for rel in pairs(FILES) do
    if rel ~= "lua/a/b.lua" and p.cat(rel) == NEW then out[#out + 1] = rel end
  end
  table.sort(out)
  return out
end
t.eq("no pattern: all of them", #rewritten(nil), 6)
t.eq(
  "a folder at any depth, one from the root, a name",
  rewritten({ "third/", "docs/old", "*.min.lua" }),
  { "lua/docs/old/x.lua", "x.lua" }
)
t.eq("a leading slash", rewritten({ "/x.lua" }), {
  "docs/old/x.lua",
  "lua/docs/old/x.lua",
  "lua/third/x.lua",
  "third/x.lua",
  "x.min.lua",
})

setup({ ignore = { "keep/" } })
p.project({
  ["keep/a.ts"] = 'import y from "../y"',
  ["keep/z.ts"] = 'import y from "../y"',
  ["y.ts"] = "",
  ["x.ts"] = 'import a from "./keep/a"',
})
p.move({ ["keep/a.ts"] = "keep/deep/a.ts" })
t.eq("the own imports of a file that is ignored", p.cat("keep/deep/a.ts"), 'import y from "../y"')
t.eq("... the import of it follows", p.cat("x.ts"), 'import a from "./keep/deep/a"')

local seen
p.refs.scan(
  { t.path("p/y.ts") },
  { op = "delete", mode = "auto", cfg = p.refs.config() },
  function(result)
    seen = #result.refs
  end
)
local function counted()
  return seen ~= nil
end
vim.wait(10000, counted, 5)
t.eq("a search that decides about a deletion counts them", seen, 1)

-- the command itself, a blank in a path
setup()
p.project({ ["my dir/a.ts"] = "", ["x.ts"] = 'import a from "./my dir/a"' })
assert(vim.uv.fs_rename(t.path("p/my dir"), t.path("p/new dir")))
require("filetree.commands").setup({})
vim.cmd([[Filetree refs moved my\ dir new\ dir]])
local function followed()
  return p.cat("x.ts") == 'import a from "./new dir/a"'
end
vim.wait(5000, followed, 5)
t.eq(":Filetree refs moved", p.cat("x.ts"), 'import a from "./new dir/a"')

setup({ ignore = { "keep/" } })
p.project({ ["y.md"] = "", ["keep/a.md"] = "[y](../y.md)", ["b.md"] = "[y](y.md)" })
local marked, staying
p.refs.for_delete({ t.path("p/y.md") }, nil, function(refs, _, _, names)
  marked, staying = p.refs.ui.unique_files(refs), names
end)
local function answered()
  return staying ~= nil
end
vim.wait(10000, answered, 5)
t.eq(
  "a delete marks the links elsewhere and names the ignored file",
  { marked, staying },
  { { "b.md" }, { "keep/a.md" } }
)

p.project({ ["[id].ts"] = "", ["i.ts"] = "", ["x.ts"] = 'import a from "./[id]"' })
assert(vim.uv.fs_rename(t.path("p/[id].ts"), t.path("p/[key].ts")))
vim.cmd([[Filetree refs moved [id].ts [key].ts]])
local function renamed()
  return p.cat("x.ts") == 'import a from "./[key]"'
end
vim.wait(5000, renamed, 5)
t.eq("a name with brackets is no pattern", p.cat("x.ts"), 'import a from "./[key]"')

local config = require("filetree.config")
config.setup({ refs = { scan = { ignore = { "a/", 3 } } } })
t.eq("a pattern that is no text", config.get().refs.scan.ignore, nil)
config.setup({ refs = { scan = { ignore = { "a/{b" } } } })
t.eq("a pattern that is no glob", config.get().refs.scan.ignore, nil)
-- Neovim 0.11 refuses no pattern: `to_lpeg` takes what is no glob
local to_lpeg = vim.glob.to_lpeg
---@diagnostic disable-next-line: duplicate-set-field
vim.glob.to_lpeg = function()
  return vim.lpeg.P(true)
end
local is_valid = require("filetree.util.glob").is_valid
for pattern, want in pairs({
  ["a/{b"] = false,
  ["a}"] = false,
  ["[a"] = false,
  ["a]"] = false,
  ["a\\"] = false,
  ["*.{js,ts}"] = true,
  ["{a,{b,c}}"] = true,
  ["[{]x"] = true,
  ["\\{a"] = true,
  ["a/**"] = true,
}) do
  t.eq("without a check in Neovim: " .. pattern, is_valid(pattern), want)
end
config.setup({ refs = { scan = { ignore = { "a/{b" } } } })
t.eq("there a pattern that is no glob is dropped, too", config.get().refs.scan.ignore, nil)
vim.glob.to_lpeg = to_lpeg
config.setup({ refs = { scan = { ignore = { "a/", "*.{js,ts}" } } } })
t.eq("a good one stays", config.get().refs.scan.ignore, { "a/", "*.{js,ts}" })

p.done()
t.finish("refs_moved_outside_spec")
