-- TESTS/refs_c_go_spec.lua -- `#include` lines of C and C++ and import paths of Go after a move.
--
--   nvim --clean --headless -u NONE -l TESTS/refs_c_go_spec.lua

local p =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/refs_project.lua")
local t = p.t
p.setup({ outgoing_links = { enabled = true } })

---@param title string
---@param files table<string, string>
---@param moves table<string, string>
---@param want table<string, string>
local function check(title, files, moves, want)
  p.project(files)
  p.move(moves)
  for rel, text in pairs(want) do
    t.eq(title .. ": " .. rel, p.cat(rel), text)
  end
end

-- ── C and C++ ─────────────────────────────────────────────────────────────────

check("beside the file", {
  ["src/a.c"] = '#include "util.h"\n#  include "./util.h" // why\n#include <util.h>\n"util.h"',
  ["src/util.h"] = "",
}, { ["src/util.h"] = "src/deep/tools.h" }, {
  ["src/a.c"] = '#include "deep/tools.h"\n#  include "./deep/tools.h" // why\n#include <deep/tools.h>\n"util.h"',
})
check("up and out of the folder", {
  ["src/a.c"] = '#include "util.h"',
  ["src/util.h"] = "",
}, { ["src/util.h"] = "other/util.h" }, { ["src/a.c"] = '#include "../other/util.h"' })
check("an include folder", {
  ["include/app/util.h"] = "",
  ["src/deep/a.cpp"] = '#include <app/util.h>\n#include "app/util.h"\n#include <stdio.h>',
}, { ["include/app/util.h"] = "include/app/core/tools.hpp" }, {
  ["src/deep/a.cpp"] = '#include <app/core/tools.hpp>\n#include "app/core/tools.hpp"\n#include <stdio.h>',
})
check("from one include folder to another", {
  ["include/app/util.h"] = "",
  ["src/a.cpp"] = "#include <app/util.h>",
}, { ["include/app/util.h"] = "lib/net/include/util.h" }, { ["src/a.cpp"] = "#include <util.h>" })
check("out of every include folder", {
  ["include/app/util.h"] = "",
  ["src/a.cpp"] = '#include <app/util.h>\n#include "app/util.h"',
}, { ["include/app/util.h"] = "doc/util.h" }, {
  ["src/a.cpp"] = '#include <app/util.h>\n#include "../doc/util.h"',
})
check("a folder", {
  ["include/app/util.h"] = "",
  ["include/app/b.h"] = '#include "util.h"\n#include "app/util.h"',
  ["src/a.cpp"] = "#include <app/util.h>",
}, { ["include/app"] = "include/core" }, {
  ["src/a.cpp"] = "#include <core/util.h>",
  ["include/core/b.h"] = '#include "util.h"\n#include "core/util.h"',
})
check("the include folder itself", {
  ["include/app/util.h"] = "",
  ["src/a.cpp"] = "#include <app/util.h>",
}, { ["include"] = "inc" }, { ["src/a.cpp"] = "#include <app/util.h>" })
check("the header beside wins", {
  ["include/util.h"] = "",
  ["src/util.h"] = "",
  ["src/a.c"] = '#include "util.h"',
}, { ["include/util.h"] = "include/tools.h" }, { ["src/a.c"] = '#include "util.h"' })
check("two include folders have it", {
  ["include/util.h"] = "",
  ["src/util.h"] = "",
  ["test/a.c"] = '#include "util.h"',
}, { ["include/util.h"] = "include/tools.h" }, { ["test/a.c"] = '#include "util.h"' })
check("no include", {
  ["a.c"] = '// #include "util.h"\n#included "util.h"\n#include "myutil.h"\n#include "util.h>',
  ["util.h"] = "",
}, { ["util.h"] = "tools.h" }, {
  ["a.c"] = '// #include "util.h"\n#included "util.h"\n#include "myutil.h"\n#include "util.h>',
})
check("the includes of a moved file", {
  ["src/a.c"] = '#include "util.h"\n#include "../x.h"\n#include "app/b.h"\n#include "gone.h"',
  ["src/util.h"] = "",
  ["x.h"] = "",
  ["include/app/b.h"] = "",
}, { ["src/a.c"] = "src/deep/a.c" }, {
  ["src/deep/a.c"] = '#include "../util.h"\n#include "../../x.h"\n#include "app/b.h"\n#include "gone.h"',
})
check("a file and its header", {
  ["src/a.c"] = '#include "a.h"\n#include "u.h"',
  ["src/a.h"] = "",
  ["src/u.h"] = "",
}, { ["src/a.c"] = "new/b.c", ["src/a.h"] = "new/b.h" }, {
  ["new/b.c"] = '#include "b.h"\n#include "../src/u.h"',
})

-- ── Go ────────────────────────────────────────────────────────────────────────

local MOD = "module example.com/app // the app\n\ngo 1.22"
check("a package", {
  ["go.mod"] = MOD,
  ["util/util.go"] = "package util",
  ["util/deep/d.go"] = "package deep",
  ["main.go"] = 'package main\n\nimport "example.com/app/util"\nimport (\n\t"fmt"\n\tu "example.com/app/util/deep" // why\n\t_ "example.com/app/util"\n\t. "example.com/app/utility"\n)\nvar s = "example.com/app/util"\nf(\n\t"example.com/app/util",\n)\nutil.F()',
}, { ["util"] = "pkg/tools" }, {
  ["main.go"] = 'package main\n\nimport "example.com/app/pkg/tools"\nimport (\n\t"fmt"\n\tu "example.com/app/pkg/tools/deep" // why\n\t_ "example.com/app/pkg/tools"\n\t. "example.com/app/utility"\n)\nvar s = "example.com/app/util"\nf(\n\t"example.com/app/util",\n)\nutil.F()',
})
check("to another module", {
  ["go.mod"] = MOD,
  ["util/util.go"] = "package util",
  ["lib/go.mod"] = "module example.com/lib",
  ["main.go"] = 'import "example.com/app/util"',
}, { ["util"] = "lib/util" }, { ["main.go"] = 'import "example.com/lib/util"' })
check("a module of its own", {
  ["go.mod"] = MOD,
  ["util/go.mod"] = "module example.com/app/util",
  ["main.go"] = 'import "example.com/app/util"',
}, { ["util"] = "tools" }, { ["main.go"] = 'import "example.com/app/util"' })
check("... below the folder", {
  ["go.mod"] = MOD,
  ["util/x.go"] = "package util",
  ["util/own/go.mod"] = "module example.com/app/util/own",
  ["main.go"] = 'import "example.com/app/util/own/x"\nimport "example.com/app/util"',
}, { ["util"] = "tools" }, {
  ["main.go"] = 'import "example.com/app/util/own/x"\nimport "example.com/app/tools"',
})
check("a file of a package", {
  ["go.mod"] = MOD,
  ["util/util.go"] = "package util",
  ["main.go"] = 'import "example.com/app/util"',
}, { ["util/util.go"] = "util/tools.go" }, { ["main.go"] = 'import "example.com/app/util"' })

-- ── Moved in a shell ──────────────────────────────────────────────────────────

p.project({
  ["go.mod"] = MOD,
  ["util/util.go"] = "package util",
  ["main.go"] = 'import "example.com/app/util"',
  ["util/a.h"] = "",
  ["x.c"] = '#include "util/a.h"',
})
assert(vim.uv.fs_rename(t.path("p/util"), t.path("p/tools")))
local ended = false
p.refs.moved(t.path("p/util"), t.path("p/tools"), function()
  ended = true
end)
local function has_ended()
  return ended
end
vim.wait(10000, has_ended, 5)
t.eq("moved before: go", p.cat("main.go"), 'import "example.com/app/tools"')
t.eq("moved before: c", p.cat("x.c"), '#include "tools/a.h"')

p.done()
t.finish("refs_c_go_spec")
