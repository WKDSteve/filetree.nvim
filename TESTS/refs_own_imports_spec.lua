-- TESTS/refs_own_imports_spec.lua -- a moved script keeps the targets of its own relative imports.
--
--   nvim --clean --headless -u NONE -l TESTS/refs_own_imports_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
local refs = require("filetree.refs")
-- no ripgrep and no git: the walk finds the same files without starting a program
local real_executable = vim.fn.executable
vim.fn.executable = function(name)
  if name == "rg" or name == "git" then return 0 end
  return real_executable(name)
end

---@param own boolean|nil
local function setup(own)
  refs.setup({
    on_move = "auto",
    providers = { ts_js = true },
    scan = { root = "cwd" },
    outgoing_links = { enabled = own ~= false },
  })
end

---A fresh project with `files` as the working directory.
---@param files table<string, string>
local function project(files)
  vim.cmd.cd(vim.fn.fnameescape(t.work))
  vim.fn.delete(t.path("p"), "rf")
  for rel, text in pairs(files) do
    t.put("p/" .. rel, vim.split(text, "\n"))
  end
  vim.cmd.cd(vim.fn.fnameescape(t.path("p")))
end

---Move every `old` to its `new`, references included.
---@param pairs_ table<string, string>
---@param opts table|nil
local function move(pairs_, opts)
  local moves, old = {}, {}
  for from, to in pairs(pairs_) do
    moves[t.path("p/" .. from)] = t.path("p/" .. to)
    old[#old + 1] = t.path("p/" .. from)
  end
  local handle = refs.prefetch(old, { op = "move" })
  for from, to in pairs(moves) do
    vim.fn.mkdir(vim.fs.dirname(to), "p")
    assert(vim.uv.fs_rename(from, to))
  end
  local done = false
  refs.handle_move(handle, moves, vim.tbl_extend("force", { op = "move" }, opts or {}), function()
    done = true
  end)
  assert(
    vim.wait(10000, function()
      return done
    end, 5),
    "the move did not end"
  )
end

local function cat(rel)
  return (t.cat("p/" .. rel):gsub("|", "\n"))
end

---The specifier of src/x.ts after it was moved to `new`.
---@param spec string
---@param new string
---@param more table<string, string>|nil
local function specifier(spec, new, more)
  local files =
    { ["src/x.ts"] = ('import a from "%s"'):format(spec), ["src/y.ts"] = "", ["z.ts"] = "" }
  project(vim.tbl_extend("force", files, more or {}))
  move({ ["src/x.ts"] = new })
  return (cat(new):match('"(.*)"'))
end

setup()
for _, case in ipairs({
  { "./y", "src/sub/x.ts", "../y" },
  { "../z", "src/sub/x.ts", "../../z" },
  { "./y", "x.ts", "./src/y" },
  { "../z", "x.ts", "./z" },
  { "./y.js", "lib/x.ts", "../src/y.js" },
  { "./style.css", "lib/x.ts", "../src/style.css" },
  { ".", "lib/x.ts", "../src" },
  { "./", "lib/x.ts", "../src/" },
  { "./y", "src/y/x.ts", "../y", "the file beside the folder" },
  { "react", "lib/x.ts", "react", "a package" },
  { "@/y", "lib/x.ts", "@/y", "an alias" },
  { "./y", "src/w.ts", "./y", "only the name changed" },
  { "./../src/y", "src/w.ts", "./../src/y", "only the name changed" },
  { "../src/y", "a/x.ts", "../src/y", "it fits the new place as it is" },
}) do
  local spec, new, want, why = unpack(case)
  t.eq(
    ("%s in src/x.ts -> %s%s"):format(spec, new, why and " (" .. why .. ")" or ""),
    specifier(spec, new),
    want
  )
end
t.eq(
  "an import that a language server put right stays",
  specifier("./w", "lib/x.ts", { ["lib/w.ts"] = "" }),
  "./w"
)

project({
  ["src/y.js"] = "",
  ["src/x.js"] = 'const a = require("./y"); import("./y"); export * from "./y"; import "./y"',
})
move({ ["src/x.js"] = "lib/x.js" })
t.eq(
  "require(), import() and export",
  cat("lib/x.js"),
  'const a = require("../src/y"); import("../src/y"); export * from "../src/y"; import "../src/y"'
)

local folder = {
  ["src/ui/a.ts"] = 'import b from "./deep/b"\nimport z from "../z"',
  ["src/ui/deep/b.ts"] = 'import a from "../a"\nimport u from ".."\nimport z from "../../z.js"',
  ["src/z.ts"] = "",
  ["main.ts"] = 'import a from "./src/ui/a"',
}
project(folder)
move({ ["src/ui"] = "lib/x/ui" })
t.eq(
  "a moved folder: out of it",
  cat("lib/x/ui/a.ts"),
  'import b from "./deep/b"\nimport z from "../../../src/z"'
)
t.eq(
  "... and from deeper",
  cat("lib/x/ui/deep/b.ts"),
  'import a from "../a"\nimport u from ".."\nimport z from "../../../../src/z.js"'
)
t.eq("... and into it", cat("main.ts"), 'import a from "./lib/x/ui/a"')

project({ ["ui/a.ts"] = 'import b from "../ui/b"', ["ui/b.ts"] = "" })
move({ ["ui"] = "knobs" })
t.eq("an import through the name of its own folder", cat("knobs/a.ts"), 'import b from "./b"')

project({ ["ui/a.ts"] = 'import u from "../ui"', ["ui.ts"] = "" })
move({ ["ui"] = "sub/knobs" })
t.eq("a file beside the folder has its name", cat("sub/knobs/a.ts"), 'import u from "../../ui"')

project({
  ["src/a.ts"] = 'import b from "./b"\nimport c from "./c.js"\nimport d from "./d"',
  ["src/b.ts"] = "",
  ["src/c.ts"] = "",
  ["src/d/index.ts"] = "",
})
move({
  ["src/a.ts"] = "lib/a.ts",
  ["src/b.ts"] = "b2.ts",
  ["src/c.ts"] = "lib/c.ts",
  ["src/d/index.ts"] = "e/index.ts",
})
t.eq(
  "moved together with what it imports",
  cat("lib/a.ts"),
  'import b from "../b2"\nimport c from "./c.js"\nimport d from "../e"'
)

project({ ["src/x.ts"] = 'import a from "./y"', ["src/y.ts"] = "" })
vim.cmd.edit(vim.fn.fnameescape(t.path("p/src/x.ts")))
local buf = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_name(buf, t.path("p/lib/x.ts"))
vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "// unsaved" })
move({ ["src/x.ts"] = "lib/x.ts" })
t.eq(
  "a buffer with unsaved text",
  table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"),
  '// unsaved\nimport a from "../src/y"'
)
vim.api.nvim_buf_delete(buf, { force = true })

project({ ["src/x.ts"] = 'import a from "./y"', ["src/y.ts"] = "" })
move({ ["src/x.ts"] = "lib/x.ts" }, { lsp_handled = true })
t.eq("a language server took care of it", cat("lib/x.ts"), 'import a from "./y"')

setup(false)
project({ ["src/x.ts"] = 'import a from "./y"', ["src/y.ts"] = "" })
move({ ["src/x.ts"] = "lib/x.ts" })
t.eq("outgoing_links off: nothing changes", cat("lib/x.ts"), 'import a from "./y"')

setup()
project({ ["src/x.ts"] = 'import a from "./assets/a.png"', ["src/assets/a.png"] = "" })
local links
refs.outgoing(t.path("p/src/x.ts"), {}, function(found)
  links = found
end)
t.eq("an import is no link to an asset that goes with the file", #links, 0)

vim.fn.executable = real_executable
vim.cmd.cd("/")
t.finish("refs_own_imports_spec")
