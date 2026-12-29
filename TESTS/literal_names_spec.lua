-- TESTS/literal_names_spec.lua -- the names of real files and folders are taken literally: no
-- lookup, command or bar may read a character of a name as syntax.
--
--   nvim --clean --headless -u NONE -l TESTS/literal_names_spec.lua

-- never the Neovim folders of the person, also when started directly (TESTS/own_dirs.lua)
local own_dirs =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/own_dirs.lua")

local this = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(this, ":p:h:h")
vim.opt.rtp:prepend(root)
for _, dep in ipairs({ "lib.nvim", "ui.nvim" }) do
  for _, candidate in ipairs({
    vim.env[dep:upper():gsub("%.", "_") .. "_DIR"] or "",
    vim.fn.fnamemodify(root, ":h") .. "/" .. dep,
    root .. "/.deps/" .. dep,
    own_dirs.data .. "/lazy/" .. dep,
  }) do
    if candidate ~= "" and vim.fn.isdirectory(candidate .. "/lua") == 1 then
      vim.opt.rtp:prepend(candidate)
      break
    end
  end
end

local passed, failed = 0, 0
local function eq(name, got, want)
  if vim.deep_equal(got, want) then
    passed = passed + 1
    print("  ok   " .. name)
  else
    failed = failed + 1
    print(("  FAIL %s  -- got %s want %s"):format(name, vim.inspect(got), vim.inspect(want)))
  end
end

local windows = vim.fn.has("win32") == 1
local work = vim.fn.tempname()
vim.fn.mkdir(work, "p")
work = vim.fs.normalize(assert(vim.uv.fs_realpath(work)), { expand_env = false })
vim.api.nvim_set_current_dir(work)

---@param path string
local function touch(path)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = assert(io.open(path, "wb"))
  f:write("x\n")
  f:close()
end

-- A name that is read as syntax leaves this folder behind in the cwd.
local MARK = work .. "/marker"
---@return boolean
local function marked()
  local there = vim.uv.fs_stat(MARK) ~= nil
  if there then vim.uv.fs_rmdir(MARK) end
  return there
end

---@type string[]  names every system accepts
local names = {
  "`mkdir marker`",
  "plain",
  "with space",
  "ümläut",
  "a~b",
  "it's",
  "$(mkdir marker)",
  "$HOME",
  "a%b",
  "#",
  "[1]",
  "{a,b}",
  "a,b",
  "-rf",
  "+x",
}
if not windows then vim.list_extend(names, { 'q"q', "*", "a?b", "line\nbreak", "back\\slash" }) end

-- What a name would match when it was read as a pattern.
touch(work .. "/roots/1/other.rockspec")
touch(work .. "/roots/a/other.rockspec")

-- ── project_root ──────────────────────────────────────────────────────────────
do
  local project_root = require("filetree.features.infra.project_root")
  for _, name in ipairs(names) do
    local dir = work .. "/roots/" .. name
    vim.fn.mkdir(dir .. "/sub", "p")
    marked()
    touch(dir .. "/file.lua")
    eq("project_root: nothing is found in " .. name, project_root.has_root(dir .. "/sub"), false)
    eq("project_root: the name does nothing: " .. name, marked(), false)
    touch(dir .. "/x-1.0-1.rockspec")
    project_root.clear_cache()
    eq("project_root: the glob marker is found in " .. name, project_root.find(dir .. "/sub"), dir)
    project_root.clear_cache()
  end

  local base = work .. "/markers"
  touch(base .. "/hidden/.x.rockspec")
  touch(base .. "/deep/src/a.sln")
  touch(base .. "/case/A.ROCKSPEC")
  local icase = vim.o.fileignorecase
  vim.o.fileignorecase = false
  eq(
    "project_root: * does not match a hidden file",
    project_root.has_root(base .. "/hidden"),
    false
  )
  eq("project_root: case counts", project_root.has_root(base .. "/case"), false)
  project_root.clear_cache()
  vim.o.fileignorecase = true
  eq("project_root: 'fileignorecase' counts too", project_root.has_root(base .. "/case"), true)
  vim.o.fileignorecase = icase
  project_root.add_markers({ "src/*.sln" })
  eq(
    "project_root: a glob marker below a folder",
    project_root.find(base .. "/deep"),
    base .. "/deep"
  )
end

-- ── find_files (builtin) ──────────────────────────────────────────────────────
do
  local shown ---@type string[]?
  local choose ---@type fun(item: string, idx: integer)?
  package.loaded["filetree.util.select"] = function(items, _, on_choice)
    shown, choose = items, on_choice
  end
  local find_files = require("filetree.features.search.find_files")
  ---@param hidden boolean
  local function setup(hidden)
    find_files.setup(
      { enabled = true, prefer = "builtin", hidden = hidden, reveal_on_open = false },
      { name = "stub", get_current_node = function() end }
    )
  end
  setup(false)
  touch(work .. "/find/1/wrong.txt")
  for _, name in ipairs(names) do
    local dir = work .. "/find/" .. name
    touch(dir .. "/b.txt")
    touch(dir .. "/sub/a.txt")
    touch(dir .. "/.hid")
    marked()
    shown = nil
    find_files.find(dir)
    eq("find_files: the files of " .. name, shown, { "b.txt", "sub/a.txt" })
    eq("find_files: the name does nothing: " .. name, marked(), false)
  end
  if choose then choose("b.txt", 1) end
  eq(
    "find_files: the chosen file is opened",
    vim.fs.basename(vim.api.nvim_buf_get_name(0)),
    "b.txt"
  )
  setup(true)
  touch(work .. "/find/plain/.dir/inner.txt")
  find_files.find(work .. "/find/plain")
  eq("find_files: hidden = true lists hidden files", shown, { ".hid", "b.txt", "sub/a.txt" })
  if vim.uv.fs_symlink(work .. "/find/1", work .. "/find/plain/link", { dir = true }) then
    setup(false)
    find_files.find(work .. "/find/plain")
    eq("find_files: a linked folder is searched", shown, { "b.txt", "link/wrong.txt", "sub/a.txt" })
  end
end

-- ── breadcrumbs ───────────────────────────────────────────────────────────────
do
  local crumbs = require("filetree.features.ui.breadcrumbs")
  local editor = vim.api.nvim_get_current_win()
  vim.cmd("vsplit")
  local tree_win = vim.api.nvim_get_current_win()
  crumbs.setup({ enabled = true, mode = "winbar" }, {
    get_winid = function()
      return tree_win
    end,
    get_current_node = function() end,
  })
  touch(work .. "/crumbs/package.json")
  vim.g.filetree_crumb = nil
  -- without "g:": Windows takes no colon in a name, and outside a function the variable is global anyway
  for _, name in ipairs({ "plain.txt", "100%.txt", "%f", "%{execute('let filetree_crumb=1')}" }) do
    local dir = work .. "/crumbs/" .. name
    touch(dir .. "/" .. name)
    crumbs.update(dir .. "/" .. name)
    -- the winbar is written through vim.schedule
    local written = false
    vim.schedule(function()
      written = true
    end)
    vim.wait(5000, function()
      return written
    end)
    local bar = vim.api.nvim_eval_statusline(
      vim.wo[editor].winbar,
      { winid = editor, use_winbar = true, maxwidth = 500 }
    ).str
    eq("breadcrumbs: the winbar shows " .. name, vim.endswith(bar, name), true)
    eq("breadcrumbs: ... twice, folder and file", select(2, bar:gsub(vim.pesc(name), "")), 2)
    local line = vim.api.nvim_eval_statusline(crumbs.component(), { maxwidth = 500 }).str
    eq("breadcrumbs: the statusline text shows " .. name, vim.endswith(line, name), true)
  end
  eq("breadcrumbs: no name is evaluated", vim.g.filetree_crumb, nil)
  crumbs.teardown()
  vim.api.nvim_win_close(tree_win, true)
end

-- ── term_run ──────────────────────────────────────────────────────────────────
do
  local term_run = require("filetree.features.system.term_run")
  local typed ---@type string?
  local warned ---@type string?
  local real_feedkeys, real_notify = vim.api.nvim_feedkeys, vim.notify
  vim.api.nvim_feedkeys = function(keys)
    typed = keys
  end
  vim.notify = function(msg)
    warned = msg
  end
  for _, char in ipairs({ "\n", "\r", "\t", "\27", "\3", "\127" }) do
    typed, warned = nil, nil
    local done = term_run.run_path(work .. "/a" .. char .. "b.txt", { backend = "cmdline" })
    local label = ("byte %d"):format(char:byte())
    eq("term_run: a path with a control character is refused: " .. label, done, false)
    eq("term_run: ... nothing is typed: " .. label, typed, nil)
    eq("term_run: ... and it is said why: " .. label, warned ~= nil, true)
  end
  for _, name in ipairs({ "plain.txt", "with space.txt", "ümläut.txt", "a~b.txt" }) do
    typed = nil
    term_run.run_path(work .. "/" .. name, { backend = "cmdline" })
    eq("term_run: typed as before: " .. name, (typed or ""):find(name, 1, true) ~= nil, true)
  end
  vim.api.nvim_feedkeys, vim.notify = real_feedkeys, real_notify
end

-- ── stage and unstage in the git view ─────────────────────────────────────────
if vim.fn.executable("git") == 1 then
  local repo = work .. "/repo"
  vim.fn.mkdir(repo, "p")
  ---@param ... string
  ---@return string
  local function git(...)
    local argv = { "git", "-C", repo, "-c", "core.autocrlf=false", ... }
    local res = vim.system(argv, { text = true }):wait(20000)
    assert(res.code == 0, res.stderr)
    return res.stdout
  end
  git("init", "-q")
  ---@return string[]
  local function staged()
    local out = git("ls-files", "-z", "--cached")
    return vim.split(out, "\0", { plain = true, trimempty = true })
  end
  local actions = {}
  for _, a in ipairs(require("filetree.native.source.git").source().actions) do
    actions[a.name] = a
  end
  ---@param action string
  ---@param name string
  local function run(action, name)
    local done = false
    actions[action].run({ { path = repo .. "/" .. name, label = name } }, {
      tree = {
        refresh = function()
          done = true
        end,
      },
    })
    vim.wait(20000, function()
      return done
    end)
    eq(action .. " ends: " .. name, done, true)
  end

  local files = { "[1].txt", "1.txt", "with space.txt", "ümläut.txt", "-a.txt", "a~b.txt" }
  if not windows then vim.list_extend(files, { "*.txt", "a?b.txt", ":x.txt" }) end
  for _, name in ipairs(files) do
    touch(repo .. "/" .. name)
  end
  for _, name in ipairs(files) do
    run("git.stage", name)
    eq("git.stage takes this file only: " .. name, staged(), { name })
    run("git.unstage", name)
    eq("git.unstage takes it out again: " .. name, staged(), {})
  end
  git("add", "-A")
  run("git.unstage", "[1].txt")
  local rest = vim.tbl_filter(function(name)
    return name ~= "[1].txt"
  end, files)
  local now = staged()
  table.sort(rest)
  table.sort(now)
  eq("git.unstage leaves the other files staged", now, rest)
else
  print("  n/a  git.stage and git.unstage: no git on this machine")
end

-- ── the path of :Filetree references, refs unused and wholocks ────────────────
do
  local asked ---@type string[]?
  require("filetree.refs.usage").count = function(files)
    asked = files
  end
  package.loaded["lib.nvim.cross.fs.lock"] = {
    supported = function()
      return false
    end,
    report = function(path)
      asked = { path }
    end,
  }
  require("filetree.commands").setup({})
  ---@param ... string  The words after `:Filetree`.
  ---@return string[]?
  local function run(...)
    asked = nil
    vim.cmd({ cmd = "Filetree", args = { ... }, magic = { file = false } })
    -- in a folder that answers slowly the references are asked for once its project is known
    if (...) ~= "wholocks" then vim.wait(10000, function()
      return asked ~= nil
    end, 5) end
    return asked
      and vim.tbl_map(function(path)
        return vim.fs.normalize(path, { expand_env = false })
      end, asked)
  end

  -- a variable whose value holds the name of another one: resolved once, not twice
  vim.env.FT_LITERAL_DIR = work .. "/args"
  vim.env.FT_LITERAL_OTHER = "elsewhere"
  for _, name in ipairs(vim.list_extend({ "$FT_LITERAL_OTHER" }, names)) do
    -- a command line has its own meaning for a backslash, a quote and a line break
    local typed = name:find("[\n\\\"']") == nil and not name:find("$", 1, true)
    local dir = work .. "/args/" .. name
    touch(dir .. "/pic.png")
    if typed then
      marked()
      local via_var = "$FT_LITERAL_DIR/" .. name
      eq(
        "references: the file in " .. name,
        run("references", via_var .. "/pic.png"),
        { dir .. "/pic.png" }
      )
      eq("references: the folder " .. name, run("references", via_var), { dir .. "/pic.png" })
      eq("refs unused: the folder " .. name, run("refs", "unused", via_var), { dir .. "/pic.png" })
      eq("the name does nothing: " .. name, marked(), false)
    end
  end

  local who_locks = require("filetree.features.infra.who_locks")
  for _, name in ipairs(names) do
    local file = work .. "/args/" .. name .. "/pic.png"
    marked()
    who_locks.run(file)
    eq("wholocks: the file in " .. name, asked, { file })
    eq("wholocks: the name does nothing: " .. name, marked(), false)
  end

  -- the node under the cursor is a real folder already: its name is not resolved at all
  local buffer = require("filetree.util.buffer")
  local is_tree_buffer = buffer.is_tree_buffer
  buffer.is_tree_buffer = function()
    return true
  end
  local filetree = require("filetree")
  local get_adapter = filetree.adapter
  for _, name in ipairs(vim.list_extend({ "$FT_LITERAL_OTHER" }, names)) do
    local dir = work .. "/args/" .. name
    filetree.adapter = function()
      return {
        get_current_node = function()
          return { path = dir }
        end,
      }
    end
    marked()
    -- a backslash in a name does not survive the plugin's one separator
    if not name:find("\\", 1, true) then
      eq("references: the node " .. name, run("references"), { dir .. "/pic.png" })
    end
    if not name:find("\\", 1, true) then
      eq("wholocks: the node " .. name, run("wholocks"), { dir })
    end
    eq("the name of the node does nothing: " .. name, marked(), false)
  end
  filetree.adapter = function()
    return { get_current_node = function() end }
  end
  eq("wholocks: no node, no guess", run("wholocks"), nil)
  buffer.is_tree_buffer, filetree.adapter = is_tree_buffer, get_adapter
  touch(work .. "/args/open.txt")
  vim.cmd.edit(vim.fn.fnameescape(work .. "/args/open.txt"))
  eq("wholocks: beside the tree the current file", run("wholocks"), { work .. "/args/open.txt" })
  vim.cmd("bwipeout")

  vim.env.FT_LITERAL_NESTED = work .. "/args/$FT_LITERAL_OTHER"
  local nested = work .. "/args/$FT_LITERAL_OTHER/pic.png"
  eq(
    "references: a variable is resolved once",
    run("references", "$FT_LITERAL_NESTED/pic.png"),
    { nested }
  )
  eq(
    "wholocks: a variable is resolved once",
    run("wholocks", "$FT_LITERAL_NESTED/pic.png"),
    { nested }
  )
  local home = vim.fs.normalize(vim.uv.os_homedir())
  eq("wholocks: ~ is resolved", run("wholocks", "~/no-such-file"), { home .. "/no-such-file" })
end

vim.api.nvim_set_current_dir(root)
vim.fn.delete(work, "rf")
print(("\n%d passed, %d failed"):format(passed, failed))
if failed > 0 then vim.cmd("cq") end
vim.cmd("qa!")
