-- TESTS/refs_python_spec.lua -- Python imports follow a renamed or moved module, and a moved file keeps its own.
--
--   nvim --clean --headless -u NONE -l TESTS/refs_python_spec.lua

local p =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/refs_project.lua")
local t, project, move, cat = p.t, p.project, p.move, p.cat

local function files(base, more)
  return vim.tbl_extend("force", base, more or {})
end

---@param title string
---@param all table<string, string>
---@param moves table<string, string>
---@param want table<string, string>
local function check(title, all, moves, want)
  project(all)
  move(moves)
  for rel, text in pairs(want) do
    t.eq(("%s [%s]"):format(title, rel), cat(rel), text)
  end
end

local function warned()
  return table.concat(t.said, "\n"):find("could not be rewritten", 1, true) ~= nil
end

p.setup({ outgoing_links = { enabled = true } })

-- ── A module imported by its name ─────────────────────────────────────────────

local PKG = {
  ["pkg/__init__.py"] = "",
  ["pkg/mod.py"] = "",
  ["pkg/a.py"] = "",
  ["pkg/sub/__init__.py"] = "",
  ["top/__init__.py"] = "",
}

---`text` in `ref` after pkg/mod.py was moved to `new`.
local function named(title, text, new, want, ref, more)
  ref = ref or "pkg/x.py"
  check(
    title,
    files(files(PKG, { [ref] = text }), more),
    { ["pkg/mod.py"] = new },
    { [ref] = want }
  )
end

local in_place = "renamed where it stands"
named(in_place, "from . import mod", "pkg/new.py", "from . import new as mod")
named(in_place, "from pkg import mod", "pkg/new.py", "from pkg import new as mod", "x.py")
named(in_place, "from .. import mod", "pkg/new.py", "from .. import new as mod", "pkg/sub/x.py")
named(in_place, "from . import mod as m", "pkg/new.py", "from . import new as m")
named(
  "the other names, parentheses and comment stay",
  "    from . import (a, mod, b as c)  # mod\r",
  "pkg/new.py",
  "    from . import (a, new as mod, b as c)  # mod\r"
)
named(
  "a list that goes on",
  "from . import (mod,\n  a)",
  "pkg/new.py",
  "from . import (new as mod,\n  a)"
)
named(
  "two statements in a line",
  "from .a import mod; from . import mod; mod.f()",
  "pkg/new.py",
  "from .a import mod; from . import new as mod; mod.f()"
)

local own = "a statement of its own"
named(own, "from . import mod", "pkg/sub/mod.py", "from .sub import mod")
named(own, "from pkg import mod", "top/mod.py", "from top import mod", "x.py")
named(own, "from . import mod", "top/mod.py", "from top import mod")
named(own, "from .. import mod", "pkg/sub/mod.py", "from . import mod", "pkg/sub/x.py")
named(own, "from pkg import mod", "mod.py", "import mod", "x.py")
named(own, "from . import mod  # a\r", "pkg/sub/mod.py", "from .sub import mod  # a\r")
named(
  own,
  "from . import a, mod, b as c  # mod\r",
  "pkg/sub/new.py",
  "from . import a, b as c; from .sub import new as mod  # mod\r"
)
named(own, "from . import (mod, a)", "pkg/sub/mod.py", "from . import (a); from .sub import mod")
named(own, "from . import mod; mod.f()", "pkg/sub/mod.py", "from .sub import mod; mod.f()")
named(own, "from . import mod as m", "pkg/sub/mod.py", "from .sub import mod as m")

local further = "in a further line of a list"
named(
  further,
  "from . import (  # mod\n    a,\n\n    mod,  # mod\n    mod2,\n)\nmod, a",
  "pkg/new.py",
  "from . import (  # mod\n    a,\n\n    new as mod,  # mod\n    mod2,\n)\nmod, a"
)
named(
  further,
  "from . import a, \\\r\n  mod\r\nmod, a\r",
  "pkg/new.py",
  "from . import a, \\\r\n  new as mod\r\nmod, a\r"
)
named(
  further,
  "from .sub import (\n  mod)\nfrom . import mod",
  "pkg/new.py",
  "from .sub import (\n  mod)\nfrom . import new as mod"
)

for _, text in ipairs({
  "from . import (mod,\n  a)",
  "from . import mod, \\\n  a",
  "from . import (\n  a,\n  mod)",
  "from . import (\n  mod\n)",
  "from . import a, \\\n  mod",
}) do
  named("another package, over several lines", text, "pkg/sub/mod.py", text)
  t.eq("... is reported", warned(), true)
end

for _, text in ipairs({
  "from .sub import mod",
  "from top import mod",
  "from . import a, module, mod2",
  "from . import *",
  "from .a import mod",
  "from . import a  # mod",
  "# from . import mod",
}) do
  named("something else of that name", text, "pkg/new.py", text)
end

for _, init in ipairs({
  "from .mod import mod",
  "from .mod import (\n  a,  # one\n  thing as mod,\n)",
  "def mod():\n  pass",
  "class mod:\n  pass",
  "mod = 1",
  "import os as mod",
}) do
  local text = "from . import mod"
  named(
    "the package binds the name: " .. init,
    text,
    "pkg/new.py",
    text,
    nil,
    { ["pkg/__init__.py"] = init }
  )
end
for _, init in ipairs({ "from . import mod", "from .mod import model\nmodel = 1" }) do
  named(
    "the package binds something else: " .. init,
    "from . import mod",
    "pkg/new.py",
    "from . import new as mod",
    nil,
    { ["pkg/__init__.py"] = init }
  )
end

check(
  "a module beside a plain directory of that name",
  { ["p/u.py"] = "", ["p/u/mod.py"] = "", ["p/x.py"] = "from .u import mod" },
  { ["p/u/mod.py"] = "p/u/new.py" },
  { ["p/x.py"] = "from .u import mod" }
)
check(
  "a directory without __init__.py",
  { ["p/u/mod.py"] = "", ["p/x.py"] = "from .u import mod" },
  { ["p/u/mod.py"] = "p/u/new.py" },
  { ["p/x.py"] = "from .u import new as mod" }
)

local DIR = { ["p/__init__.py"] = "", ["p/d/__init__.py"] = "", ["p/x.py"] = "from . import d, e" }
check("a package", DIR, { ["p/d"] = "p/n" }, { ["p/x.py"] = "from . import n as d, e" })
check("a package", DIR, { ["p/d"] = "q/d" }, { ["p/x.py"] = "from . import e; from q import d" })
check(
  "a directory of data",
  { ["p/__init__.py"] = "", ["p/d/data.json"] = "", ["p/x.py"] = "from . import d, e" },
  { ["p/d"] = "p/n" },
  { ["p/x.py"] = "from . import d, e" }
)
check(
  "a file imports the package it lies in",
  { ["o/x.py"] = "from . import a\nfrom .. import o", ["o/a.py"] = "" },
  { ["o"] = "n" },
  { ["n/x.py"] = "from . import a\nfrom .. import n as o" }
)
check(
  "several modules of one statement at once",
  files(PKG, { ["pkg/x.py"] = "from . import a, mod, b", ["pkg/b.py"] = "" }),
  { ["pkg/a.py"] = "pkg/sub/a.py", ["pkg/mod.py"] = "pkg/sub/m.py", ["pkg/b.py"] = "pkg/c.py" },
  { ["pkg/x.py"] = "from . import c as b; from .sub import a, m as mod" }
)

-- ── Modules by their path ─────────────────────────────────────────────────────

local LIST = { ["utils.py"] = "" }
for text, want in pairs({
  ["import os, utils"] = "import os, helpers",
  ["  import os as o, utils as u, sys"] = "  import os as o, helpers as u, sys",
  ["import utils, utils  # utils\r"] = "import helpers, helpers  # utils\r",
  ["from os import path, utils"] = "from os import path, utils",
  ["import os  # then, utils"] = "import os  # then, utils",
  ["import os, utils.sub"] = "import os, utils.sub",
  ["import os, myutils"] = "import os, myutils",
  ["print(import_, utils)"] = "print(import_, utils)",
  ["import os; print(os, utils)"] = "import os; print(os, utils)",
  ["from foo import utils\nimport utils"] = "from foo import utils\nimport helpers",
}) do
  check(
    "a list of imports",
    files(LIST, { ["x.py"] = text }),
    { ["utils.py"] = "helpers.py" },
    { ["x.py"] = want }
  )
end
check(
  "spacing and what follows",
  { ["pkg/u.py"] = "", ["x.py"] = "from  pkg.u  import  a\nimport pkg.u as u, os\nimport pkg.uu" },
  { ["pkg/u.py"] = "pkg/v.py" },
  { ["x.py"] = "from  pkg.v  import  a\nimport pkg.v as u, os\nimport pkg.uu" }
)
for _, new in ipairs({ "pkg/my-u.py", "pkg/u.v2.py", "pkg/2u.py" }) do
  local text = "from pkg.u import a"
  check(
    "no import can name " .. new,
    { ["pkg/u.py"] = "", ["x.py"] = text },
    { ["pkg/u.py"] = new },
    { ["x.py"] = text }
  )
  t.eq("... and that is said", warned(), true)
end

local SRC =
  { ["src/pkg/__init__.py"] = "", ["src/pkg/u.py"] = "", ["src/pkg/sub/__init__.py"] = "" }
local function src(title, text, moves, want, more)
  check(title, files(files(SRC, { ["tests/x.py"] = text }), more), moves, { ["tests/x.py"] = want })
end
src(
  "below src/",
  "from pkg.u import f\nimport os, pkg.u as u\nfrom pkg import u",
  { ["src/pkg/u.py"] = "src/pkg/v.py" },
  "from pkg.v import f\nimport os, pkg.v as u\nfrom pkg import v as u"
)
src(
  "below src/",
  "from pkg.u import f",
  { ["src/pkg/u.py"] = "src/pkg/sub/u.py" },
  "from pkg.sub.u import f"
)
src(
  "a package below src/",
  "import pkg\nfrom pkg.u import f\nfrom pkg import u",
  { ["src/pkg"] = "src/new" },
  "import new\nfrom new.u import f\nfrom new import u"
)
src(
  "a name from the project",
  "import src.pkg.u",
  { ["src/pkg/u.py"] = "src/pkg/v.py" },
  "import src.pkg.v"
)
src(
  "the project comes first",
  "from pkg.u import f",
  { ["src/pkg/u.py"] = "src/pkg/v.py" },
  "from pkg.u import f",
  { ["pkg/u.py"] = "" }
)
check(
  "src/ belongs to the project around it",
  { ["one/src/u.py"] = "", ["one/t.py"] = "import u", ["two/t.py"] = "import u" },
  { ["one/src/u.py"] = "one/src/v.py" },
  { ["one/t.py"] = "import v", ["two/t.py"] = "import u" }
)
check(
  "beside a pyproject.toml",
  { ["one/pyproject.toml"] = "", ["one/pkg/u.py"] = "", ["one/t.py"] = "from pkg.u import f" },
  { ["one/pkg/u.py"] = "one/pkg/v.py" },
  { ["one/t.py"] = "from pkg.v import f" }
)

check("a relative import follows out of its directory", {
  ["pkg/__init__.py"] = "",
  ["pkg/u.py"] = "",
  ["pkg/x.py"] = "from .u import f\nfrom .uu import g",
}, { ["pkg/u.py"] = "pkg/sub/v.py" }, { ["pkg/x.py"] = "from .sub.v import f\nfrom .uu import g" })
check("... with more dots", {
  ["pkg/__init__.py"] = "",
  ["pkg/sub/__init__.py"] = "",
  ["pkg/sub/u.py"] = "",
  ["pkg/sub/x.py"] = "from .u import f",
}, { ["pkg/sub/u.py"] = "pkg/u.py" }, { ["pkg/sub/x.py"] = "from ..u import f" })
check("... by the absolute name", {
  ["pkg/__init__.py"] = "",
  ["pkg/u.py"] = "",
  ["pkg/x.py"] = "from .u import f",
  ["top/__init__.py"] = "",
}, { ["pkg/u.py"] = "top/u.py" }, { ["pkg/x.py"] = "from top.u import f" })
check("the package of that name is meant", {
  ["p/__init__.py"] = "",
  ["p/u.py"] = "",
  ["p/x.py"] = "from .u import f",
  ["p/u/__init__.py"] = "",
}, { ["p/u.py"] = "p/v.py" }, { ["p/x.py"] = "from .u import f" })
check("a module is meant before a plain directory", {
  ["p/__init__.py"] = "",
  ["p/u.py"] = "",
  ["p/u/a.py"] = "",
  ["p/x.py"] = "from .u import f\nfrom .u.a import g",
}, { ["p/u"] = "p/v" }, { ["p/x.py"] = "from .u import f\nfrom .v.a import g" })

-- ── Uses of an imported module ────────────────────────────────────────────────

local UTIL = { ["pkg/util/shared.py"] = "", ["pkg/util/other.py"] = "", ["utils.py"] = "" }
local function used(title, code, moves, want)
  check("uses, " .. title, files(UTIL, { ["x.py"] = code }), moves, { ["x.py"] = want })
end
local SHARED = { ["pkg/util/shared.py"] = "pkg/util/common.py" }
used(
  "by the path",
  "import pkg.util.shared\npkg.util.shared.greet(pkg.util.shared.X)\nf(pkg.util.shared)",
  SHARED,
  "import pkg.util.common\npkg.util.common.greet(pkg.util.common.X)\nf(pkg.util.common)"
)
used(
  "by the name",
  "import os, utils\nutils.f()\nx = [utils, os]\nreturn utils",
  { ["utils.py"] = "helpers.py" },
  "import os, helpers\nhelpers.f()\nx = [helpers, os]\nreturn helpers"
)
used(
  "into a package",
  "import utils\nutils.f()",
  { ["utils.py"] = "pkg/utils.py" },
  "import pkg.utils\npkg.utils.f()"
)
used(
  "in the line of the import",
  "import utils; utils.f()",
  { ["utils.py"] = "helpers.py" },
  "import helpers; helpers.f()"
)
used(
  "with a name of its own",
  "import utils as u\nu.f(utils.g)",
  { ["utils.py"] = "helpers.py" },
  "import helpers as u\nu.f(utils.g)"
)
used(
  "not imported",
  "utils.f()\nfrom a import utils",
  { ["utils.py"] = "helpers.py" },
  "utils.f()\nfrom a import utils"
)
local prose =
  'import utils\n"""The utils of it."""\nf(utils=1)\na.utils.f()\nmyutils.f()\nutils2.f()\nself.utils = 1'
used(
  "something else",
  prose,
  { ["utils.py"] = "helpers.py" },
  (prose:gsub("^import utils", "import helpers"))
)
local JSON =
  'import utils\nopen("utils.json")\n# utils.f()\n"""\nutils.f()\n"""\nprint(f"utils.x {utils.f()} {{utils.f()}}")'
used(
  "in strings and comments",
  JSON,
  { ["utils.py"] = "pkg/utils.py" },
  (JSON:gsub("^import utils", "import pkg.utils"):gsub("{utils", "{pkg.utils", 1))
)
for _, other in ipairs({
  "def f(a, utils):",
  "utils = 1",
  "for utils in x:",
  "g = lambda utils: 1",
  "with x as utils:",
}) do
  local shadowed = "import utils\n" .. other .. "\n    utils.f()"
  used(
    "another meaning: " .. other,
    shadowed,
    { ["utils.py"] = "helpers.py" },
    (shadowed:gsub("^import utils", "import helpers"))
  )
end
used(
  "a default value",
  "import utils\ndef f(x=utils):\n    utils.f()",
  { ["utils.py"] = "helpers.py" },
  "import helpers\ndef f(x=helpers):\n    helpers.f()"
)
used(
  "of a neighbour",
  "import pkg.util.other\npkg.util.other.f()\npkg.util.shared.f()",
  SHARED,
  "import pkg.util.other\npkg.util.other.f()\npkg.util.shared.f()"
)
used(
  "below a renamed folder",
  "import pkg.util.shared\npkg.util.shared.f()\npkg.f()",
  { ["pkg/util"] = "pkg/tools" },
  "import pkg.tools.shared\npkg.tools.shared.f()\npkg.f()"
)

-- ── A moved file's own imports ────────────────────────────────────────────────

local OWN = {
  ["pkg/__init__.py"] = "",
  ["pkg/y.py"] = "",
  ["pkg/sub/__init__.py"] = "",
  ["pkg/sub/z.py"] = "",
  ["top/__init__.py"] = "",
}
local function moved(title, text, new, want)
  check(title, files(OWN, { ["pkg/x.py"] = text }), { ["pkg/x.py"] = new }, { [new] = want })
end
moved(
  "a moved file",
  "from . import y\nfrom .y import f\nfrom .sub.z import g",
  "pkg/sub/x.py",
  "from .. import y\nfrom ..y import f\nfrom .z import g"
)
moved(
  "no package holds both",
  "from . import y\nfrom .y import f",
  "top/x.py",
  "from pkg import y\nfrom pkg.y import f"
)
moved(
  "absolute imports stay",
  "import os\nfrom pkg.y import f",
  "top/x.py",
  "import os\nfrom pkg.y import f"
)
moved("only the name changed", "from .y import f", "pkg/w.py", "from .y import f")
check(
  "a project without __init__.py",
  { ["app/a/x.py"] = "from .y import f\nfrom . import y", ["app/a/y.py"] = "", ["app/b/z.py"] = "" },
  { ["app/a/x.py"] = "app/b/x.py" },
  { ["app/b/x.py"] = "from ..a.y import f\nfrom ..a import y" }
)
check("the absolute name starts at the outermost package", {
  ["src/a/__init__.py"] = "",
  ["src/a/x.py"] = "from .y import f",
  ["src/a/y.py"] = "",
  ["src/b/__init__.py"] = "",
}, { ["src/a/x.py"] = "src/b/x.py" }, { ["src/b/x.py"] = "from a.y import f" })
check(
  "the names below src/",
  { ["src/a/x.py"] = "from .y import f", ["src/a/y.py"] = "" },
  { ["src/a/x.py"] = "tests/x.py" },
  { ["tests/x.py"] = "from a.y import f" }
)
check(
  "a file moved into the directory beside the module",
  { ["p/__init__.py"] = "", ["p/u.py"] = "", ["p/x.py"] = "from .u import f", ["p/u/a.py"] = "" },
  { ["p/x.py"] = "p/u/x.py" },
  { ["p/u/x.py"] = "from ..u import f" }
)
check(
  "an __init__.py that moves alone",
  { ["p/__init__.py"] = "from . import m\nfrom .m import f", ["p/m.py"] = "" },
  { ["p/__init__.py"] = "q/__init__.py" },
  { ["q/__init__.py"] = "from p import m\nfrom p.m import f" }
)
check(
  "a moved package",
  {
    ["pkg/__init__.py"] = "",
    ["pkg/z.py"] = "",
    ["pkg/in/__init__.py"] = "",
    ["pkg/old/__init__.py"] = "",
    ["pkg/old/a.py"] = "from . import b\nfrom .b import f\nfrom ..z import g",
    ["pkg/old/b.py"] = "",
  },
  { ["pkg/old"] = "pkg/in/old" },
  { ["pkg/in/old/a.py"] = "from . import b\nfrom .b import f\nfrom ...z import g" }
)
check(
  "moved together with what it imports",
  files(OWN, { ["pkg/x.py"] = "from . import y\nfrom .y import f" }),
  { ["pkg/x.py"] = "top/x.py", ["pkg/y.py"] = "top/y.py" },
  { ["top/x.py"] = "from . import y\nfrom .y import f" }
)

project(files(OWN, { ["pkg/x.py"] = "from . import y" }))
vim.cmd.edit(vim.fn.fnameescape(t.path("p/pkg/x.py")))
local buf = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "# unsaved" })
move({ ["pkg/y.py"] = "pkg/w.py" })
t.eq(
  "a buffer with unsaved text",
  table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"),
  "# unsaved\nfrom . import w as y"
)
vim.api.nvim_buf_delete(buf, { force = true })

p.setup({ outgoing_links = { enabled = false } })
moved("outgoing_links off", "from .y import f", "top/x.py", "from .y import f")

p.done()
t.finish("refs_python_spec")
