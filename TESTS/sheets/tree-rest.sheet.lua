-- Feature sheet: the keys left over -- git and diagnostics order, jumps between changed files, hidden names, the mouse,
-- paging a preview, an action by its name, and what only reports.
-- Automated, in a child editor with a UI attached, git run for real in a repository of the sheet: each key or click is
-- looked at in the rows of the tree, its cursor or the text beside it.
return {
  id = "filetree.tree-rest",
  title = "filetree.nvim: changed files, hidden names, mouse, preview pages and reports",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  feature = "filetree.tree-rest",
  engine = "rpc",
  minit = "TESTS/minimal_init_sheet_files.lua",
  sizes = { { rows = 30, cols = 100 } },
  requires = { { lua = [[vim.fn.executable("git") == 1]], reason = "no git" } },
  steps = {
    {
      lua = [[local long = {}
      for i = 1, 200 do long[i] = "line " .. i end
      B.start({
        files = { "a.txt", "b.txt", "c.txt", "dir/in.txt", "node_modules/x.js", "z.txt" },
        text = { ["a.txt"] = table.concat(long, "\n") .. "\n" },
        features = { git_status = { enabled = true }, sort_cycle = { enabled = true },
          context_menu = { enabled = true }, spotlight_node = { enabled = true }, watcher_quarantine = { enabled = true },
          who_locks = { enabled = true }, size_info = { enabled = true }, find_files = { enabled = true }, grep_in_dir = { enabled = true },
        },
      })
      local function git(...)
        local res = vim.system({ "git", "-c", "user.name=sheet", "-c", "user.email=sheet@example.test", "-c", "commit.gpgsign=false", ... }, { cwd = B.dir, text = true }):wait()
        assert(res.code == 0, res.stderr)
      end
      git("init", "-q") git("add", ".") git("commit", "-q", "-m", "first")
      B.put("b.txt", "changed") B.put("z.txt", "changed")
      function B.above(a, b) return B.adapter.get_node_line(B.path(a)) < B.adapter.get_node_line(B.path(b)) end
      -- the row of the screen an entry is in, counted from 0
      function B.row(rel) return vim.fn.screenpos(B.tree(), B.adapter.get_node_line(B.path(rel)), 1).row - 1 end]],
      note = "a repository, b.txt and z.txt changed",
      timeout = 40000, -- three starts of git, and the hooks of the machine at the commit
    },
    { wait = [[B.ready() and B.shows("a.txt b.txt z.txt")]] },

    -- git
    { lua = [[B.at("a.txt")]] },
    { keys = ":Filetree git refresh<CR>", note = ":Filetree git refresh" },
    { steady = 600 },
    { keys = "]g", note = "]g: the next changed file" },
    { wait = [[B.node() == "b.txt"]] },
    { keys = "]g" },
    { wait = [[B.node() == "z.txt"]] },
    { keys = "[g", note = "[g: the one before" },
    { wait = [[B.node() == "b.txt"]] },
    { keys = "<leader>og", note = "<leader>og: changed files first" },
    { wait = [[B.above("z.txt", "a.txt")]] },
    { keys = "<leader>og" },
    { wait = [[B.above("a.txt", "z.txt")]], note = "and back" },
    {
      lua = [[local buf = vim.fn.bufadd(B.path("c.txt")) vim.fn.bufload(buf)
      vim.diagnostic.set(vim.api.nvim_create_namespace("sheet"), buf, { { lnum = 0, col = 0, message = "x", severity = 1 } }) B.focus()]],
      note = "an error in c.txt",
    },
    { keys = "<leader>od", note = "<leader>od: files with diagnostics first" },
    { wait = [[B.above("c.txt", "a.txt")]] },
    { keys = "<leader>od" },
    { wait = [[B.above("a.txt", "c.txt")]] },

    -- hidden names
    { lua = [[B.focus() B.hidden = B.shows("node_modules/")]] },
    { keys = "H", note = "H" },
    { wait = [[B.shows("node_modules/") ~= B.hidden]] },
    { keys = "H", note = "H again" },
    { wait = [[B.shows("node_modules/") == B.hidden]] },

    -- by name
    { lua = [[B.at("dir")]] },
    { keys = ":Filetree action open<CR>", note = ":Filetree action" },
    { wait = [[B.shows("in.txt")]] },
    { keys = "<Esc>", note = "<Esc>: nothing to take back" },
    { expect = [[B.back() and B.shows("in.txt")]] },

    -- mouse
    {
      lua = [[vim.o.mousetime = 2000 vim.api.nvim_input(("<LeftMouse><8,%d>"):format(B.row("dir")))]],
    },
    { wait = [[B.node() == "dir"]], note = "a click puts the cursor there" },
    {
      lua = [[vim.api.nvim_input(("<2-LeftMouse><8,%d>"):format(B.row("dir")))]],
      note = "a double click",
    },
    { wait = [[B.shows("dir/", "in.txt")]], note = "closes the folder" },

    { lua = [[B.at("a.txt")]] },
    { lua = [[vim.api.nvim_input(("<2-RightMouse><8,%d>"):format(B.row("a.txt")))]] },
    { wait = [[B.asks("Open")]], note = "right click number 2 in a row: the menu" },
    { input = "<Esc>" },
    { wait = [[B.back()]] },
    { lua = [[vim.api.nvim_input(("<3-RightMouse><8,%d>"):format(B.row("a.txt")))]] },
    { wait = [[B.asks("Open")]], note = "right click number 3 in a row: the menu" },
    { input = "<Esc>" },
    { wait = [[B.back()]] },
    { lua = [[vim.api.nvim_input(("<4-RightMouse><8,%d>"):format(B.row("a.txt")))]] },
    { wait = [[B.asks("Open")]], note = "right click number 4 in a row: the menu" },
    { input = "<Esc>" },
    { wait = [[B.back()]] },

    -- reports and other plugins
    { lua = [[package.loaded["spotlight"] = { add = function(name) B.lit = name end }]] },
    { keys = "<leader>sp", note = "<leader>sp: the name goes to spotlight.nvim (a stand-in)" },
    { wait = [[B.lit == "a.txt"]] },
    { lua = [[B.put("a.txt", B.cat("a.txt") .. ("x"):rep(5000) .. "\n")]] },
    { keys = ":Filetree size refresh<CR>", note = ":Filetree size refresh" },
    { wait = [[B.see("6.5 KB")]], note = "the new size" },
    { keys = ":Filetree watcher enter 60000<CR>", note = ":Filetree watcher enter" },
    { expect = [[require("filetree").feature("watcher_quarantine").is_active()]] },
    { keys = ":Filetree watcher exit<CR>", note = ":Filetree watcher exit" },
    { expect = [[not require("filetree").feature("watcher_quarantine").is_active()]] },
    {
      lua = [[require("lib.nvim.cross.fs.lock").report = function(path, done) done({ "file: " .. path }) end
      -- the report is longer than the command line: <Esc> answers Neovim's "Press ENTER"
      vim.api.nvim_input(":Filetree wholocks " .. vim.fn.fnameescape(B.path("a.txt")) .. "<CR><Esc>")]],
      note = ":Filetree wholocks <file>, the search for the program a stand-in",
    },
    { wait = [[B.heard("own tree fs_event watchers")]] },
    { lua = [[B.at("c.txt")]] },
    { input = ":Filetree wholocks<CR>", note = ":Filetree wholocks: the entry under the cursor" },
    { input = "<Esc>" },
    { wait = [[B.heard("/c.txt")]] },
    { lua = [[B.at("a.txt")]] },

    -- the pickers of pickers.nvim, a stand-in
    {
      lua = [[package.loaded["pickers.integrations.filetree"] = {
        available = function() return true end,
        files = function(dir) B.picked = "files " .. vim.fs.normalize(dir) return true end,
        grep = function(dir) B.picked = "grep " .. vim.fs.normalize(dir) return true end,
      }
      B.at("dir")]],
    },
    { keys = "tf", note = "tf" },
    { wait = [[vim.startswith(B.picked or "", "files " .. B.dir)]] },
    { keys = "tg", note = "tg" },
    { wait = [[B.picked == "grep " .. B.path("dir")]] },

    -- pages of a preview
    { lua = [[B.at("a.txt")]] },
    { keys = "<Tab>" },
    { wait = [[B.see("line 1 ")]] },
    { keys = "<PageDown>", note = "<PageDown>" },
    { wait = [[not B.see("line 1 ") and B.see("line 40")]] },
    { expect = [[B.back()]], note = "the cursor stays in the tree" },
    { keys = "<PageUp>", note = "<PageUp>" },
    { wait = [[B.see("line 1 ")]] },
    { keys = "<Tab>" },

    { expect = [[vim.v.errmsg == ""]], note = "and nothing raised" },
  },
  manual = {
    "Windows: a file held open by a real program (Word, a PDF viewer): `:Filetree wholocks` names that program",
  },
}
