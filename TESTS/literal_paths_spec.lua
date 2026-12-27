-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/literal_paths_spec.lua -- a folder that is really called `$FT_LITERAL`, while a variable of that name is
-- set to "val" and a folder "val" lies beside it. What names something real (a node, a line of ripgrep, the
-- target of a link, the cwd) stays that; what a person types is expanded, once.
--
--   nvim --clean --headless -u NONE -l TESTS/literal_paths_spec.lua

-- argv as the plugin names it, not the full path it starts: that is planted_program_spec.lua's business
package.loaded["filetree.util.start_argv"] = nil
package.preload["filetree.util.start_argv"] = function()
  return function(argv)
    return argv
  end
end

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
local LIT = "$FT_LITERAL"
vim.env.FT_LITERAL = "val"

-- ripgrep is a stand-in that names the files in `rg_hits`; nil: there is none, the walk finds them
local rg_hits
local real_executable, real_system = vim.fn.executable, vim.system
vim.fn.executable = function(name)
  if name == "rg" then return rg_hits and 1 or 0 end
  if name == "git" then return 0 end
  return real_executable(name)
end
vim.system = function(_, _, on_exit)
  on_exit({ code = 0, signal = 0, stdout = table.concat(rg_hits, "\n") .. "\n", stderr = "" })
  return { kill = function() end }
end
local prompted, typed
vim.ui.input = function(opts, cb)
  prompted = opts.default
  cb(typed or opts.default)
end
package.loaded["ui.kit"] = {
  input = function(opts)
    opts.on_submit(typed)
  end,
}

local path = require("filetree.util.path")
local refs = require("filetree.refs")
local scan = require("filetree.refs.scan")
local report = require("filetree.refs.report")
refs.setup({
  on_rename = "auto",
  scan = { root = "cwd" },
  providers = { markdown = true, ts_js = true },
})
vim.cmd.cd(vim.fn.fnameescape(t.work))

---Rename `from` to `to` and update what refers to it, as a rename in the tree does.
local function rename(from, to)
  local handle = refs.prefetch({ t.path(from) }, { op = "rename" })
  local done = false
  handle.await(function(result)
    assert(vim.uv.fs_rename(t.path(from), t.path(to)))
    refs.handle_result(result, { [t.path(from)] = t.path(to) }, { op = "rename" })
    done = true
  end)
  assert(vim.wait(10000, function()
    return done
  end, 5))
end

-- ── references: what is searched, and what is written ─────────────────────────
for _, how in ipairs({ "ripgrep", "the walk" }) do
  t.put(LIT .. "/i.md", { "[x](x.md)" })
  t.put(LIT .. "/x.md", { "" })
  t.put("val/i.md", { "[x](x.md)" })
  t.put("val/x.md", { "" })
  rg_hits = how == "ripgrep" and { t.path(LIT .. "/i.md"), t.path("val/i.md") } or nil
  rename(LIT .. "/x.md", LIT .. "/y.md")
  t.eq(how .. ": the link beside the renamed file follows", t.cat(LIT .. "/i.md"), "[x](y.md)")
  t.eq("... the one in the other folder does not", t.cat("val/i.md"), "[x](x.md)")
end
rg_hits = nil

t.eq(
  "a file ripgrep could not open is named as it is",
  scan.rg_open_errors("rg: " .. t.path(LIT .. "/i.md") .. ": Permission denied (os error 13)\n"),
  { t.path(LIT .. "/i.md") }
)

t.put("abs.md", { ("[z](%s)"):format(t.path("z.md")) })
t.put("z.md", { "" })
rename("z.md", LIT .. "/z.md")
t.eq(
  "an absolute link names the new folder",
  t.cat("abs.md"),
  ("[z](%s)"):format(t.path(LIT .. "/z.md"))
)
rename(LIT .. "/z.md", "z.md")
t.eq("... and is found there again", t.cat("abs.md"), ("[z](%s)"):format(t.path("z.md")))

t.put("j.md", { ("[v](val/i.md) [i](%s/i.md)"):format(LIT) })
rename("val", "renamed")
t.eq(
  "a folder is renamed: only the link into that one follows",
  t.cat("j.md"),
  ("[v](renamed/i.md) [i](%s/i.md)"):format(LIT)
)
rename("renamed", "val")
-- a delete marks the links into what is gone, so one folder must not pass for the other
t.eq(
  "a file in the one folder is not in the other",
  require("filetree.refs.pathutil").under(t.path(LIT .. "/i.md"), t.path("val")),
  false
)

for dir, src in pairs({ [LIT] = "src", val = "other" }) do
  t.put(dir .. "/tsconfig.json", { ('{"compilerOptions":{"paths":{"@/*":["%s/*"]}}}'):format(src) })
end
t.put(LIT .. "/main.ts", { 'import a from "@/a"' })
t.put(LIT .. "/src/a.ts", { "" })
rename(LIT .. "/src/a.ts", LIT .. "/src/b.ts")
t.eq("the tsconfig beside the file counts", t.cat(LIT .. "/main.ts"), 'import a from "@/b"')

local home = path.slashify(vim.uv.os_homedir())
t.eq(
  "a link target: `~` is the home folder, a `$` in it is not a variable",
  require("filetree.refs.pathutil").resolve_candidates("~/" .. LIT .. "/x", t.path("j.md"), t.work)[1],
  home .. "/" .. LIT .. "/x"
)

-- ── paths handed on: a link, a terminal, the clipboard ────────────────────────
t.eq("to_unix", path.to_unix(t.path(LIT .. "/x")), t.path(LIT .. "/x"))
t.eq("to_win", path.to_win(t.path(LIT .. "/x")), (t.path(LIT .. "/x"):gsub("/", "\\")))
t.eq(
  "a relative link target",
  path.dot_relative(t.path(LIT .. "/x"), t.path("val")),
  "../" .. LIT .. "/x"
)

-- ── the file list ─────────────────────────────────────────────────────────────
local list = require("filetree.features.paths.copy_file_list")
list.setup({ keymap_files_abs = false, keymap_files_rel = false }, t.adapter)
t.at("j.md")
assert(vim.uv.chdir(t.path(LIT))) -- `:cd` would go to "val"
list.save_files()
t.eq("the file list: the cwd is offered", prompted, t.path(LIT .. "/file-list.txt"))
t.eq("... and accepted, that is where it goes", {
  t.cat(LIT .. "/file-list.txt") ~= nil,
  t.cat("val/file-list.txt"),
}, { true })
typed = t.path(LIT) .. "/$FT_LITERAL.txt"
list.save_files()
t.eq("... typed behind it, a variable is expanded", t.cat(LIT .. "/val.txt") ~= nil, true)
typed = t.path("$FT_LITERAL/typed.txt"):gsub("^" .. vim.pesc(t.path(LIT)), t.path("./" .. LIT))
list.save_files()
t.eq("... and in a path typed as a whole", t.cat("val/typed.txt") ~= nil, true)
t.eq("... `~` too", path.from_prompt("~/x", t.work), home .. "/x")
assert(vim.uv.chdir(t.work))

-- ── what is typed is expanded once ────────────────────────────────────────────
vim.env.FT_OUTER = t.path(LIT)
t.eq("a typed argument", report.resolve_target("$FT_OUTER/i.md"), t.path(LIT .. "/i.md"))
t.eq("... a typed or configured path", path.to_absolute("$FT_OUTER/i.md"), t.path(LIT .. "/i.md"))

local env_roots = require("filetree.util.env_roots")
env_roots.setup({ extra = { FT_ROOT = t.path(LIT) } })
local link = require("filetree.features.fileops.link_create")
link.setup({ enabled = true, relative = "never" }, t.adapter)
t.put("links/here", { "" })
t.at("links/here")
-- neither target exists: the message names what was looked for, and no link is made
typed = "$FT_ROOT/nothing-here"
link.create()
t.eq(
  "the target of a new link: the root stays as it is",
  t.said[#t.said]:find(LIT .. "/nothing-here", 1, true) ~= nil,
  true
)
typed = "$FT_ROOT/$FT_LITERAL-none"
link.create()
t.eq("... the rest is expanded", t.said[#t.said]:find(LIT .. "/val-none", 1, true) ~= nil, true)

-- ── a folder that is only read ────────────────────────────────────────────────
for _, dir in ipairs({ LIT, "val" }) do
  t.put(dir .. "/.git/HEAD", { "" })
  t.put(dir .. "/sub/in_" .. (dir == LIT and "literal" or "other") .. "/x", { "" })
end
t.eq(
  "the repository of a file",
  require("filetree.native.source.git").repo_of(t.path(LIT .. "/sub")),
  t.path(LIT)
)
t.eq(
  "the folders to pick from",
  (require("filetree.features.search.find_files").collect_dirs(t.path(LIT .. "/sub"), false, 10)),
  { "in_literal" }
)

local backup = require("filetree.features.infra.safety.backup")
backup.init({ enabled = true, backup_dir = "$FT_OUTER/backups", max_backups = 1 })
t.put("doc", { "" })
backup.create(t.path("doc"))
vim.uv.sleep(5)
local kept = backup.create(t.path("doc"))
t.eq("the backups: listed where they are, the older one removed", backup.list(), { kept })

local real_data, real_home, real_has = vim.env.XDG_DATA_HOME, vim.env.HOME, vim.fn.has
vim.env.XDG_DATA_HOME = t.path(LIT .. "/data")
local xdg = require("filetree.features.fileops.trash.xdg")
local item = xdg.reserve(t.path("doc"))
t.put(LIT .. "/data/Trash/files/doc", { "" })
t.eq("the trash: an item is found by its record", xdg.find({ t.path("doc") }), item)
vim.env.XDG_DATA_HOME = t.path("no-data")
vim.env.HOME = t.path(LIT .. "/home")
vim.fn.has = function(what)
  return what == "mac" and 1 or real_has(what)
end
local undo = require("filetree.features.fileops.trash.undo")
undo._run = function(argv, cb)
  cb(vim.uv.fs_rename(argv[2], argv[3]) == true, "", 0)
end
local before = undo.before(t.path("doc"))
vim.fn.mkdir(vim.env.HOME .. "/.Trash", "p")
assert(vim.uv.fs_rename(t.path("doc"), vim.env.HOME .. "/.Trash/doc 2"))
undo.record(t.path("doc"), before)
undo.last().platform = "mac"
undo.restore_last()
t.eq("... on macOS by the file itself", t.cat("doc"), "")
vim.env.XDG_DATA_HOME, vim.env.HOME, vim.fn.has = real_data, real_home, real_has

local real_stdpath = vim.fn.stdpath
vim.fn.stdpath = function(what)
  return what == "data" and t.path("store") or real_stdpath(what)
end
local session = require("filetree.features.org.session")
local shown = t.path("val")
t.adapter.get_root_path = function()
  return shown
end
t.adapter.set_root = function(dir)
  shown = dir
end
session.setup({ enabled = true, auto_save = false, auto_restore = false }, t.adapter)
vim.cmd("enew")
assert(vim.uv.chdir(t.path(LIT)))
session.save()
local store = vim.json.decode(t.cat("store/filetree/sessions.json"))
t.eq("a session: the other folder is not a root of this project", store[t.path(LIT)].root, nil)
store[t.path(LIT)].root = t.path("val")
t.put("store/filetree/sessions.json", { vim.json.encode(store) })
session.setup({ enabled = true, auto_save = false, auto_restore = false }, t.adapter)
shown = "untouched"
session.restore()
vim.wait(300)
t.eq("... nor is it restored when the store says so", shown, "untouched")
session.teardown()
vim.fn.stdpath = real_stdpath
assert(vim.uv.chdir(t.work))

vim.env.FT_LITERAL, vim.env.FT_OUTER = nil, nil
vim.fn.executable, vim.system = real_executable, real_system
vim.cmd.cd("/")
t.finish("literal_paths_spec")
