-- Feature sheet: keys and commands that hand an entry to another program or plugin, and the switches behind the tree.
-- Automated, in a child editor with a UI attached: every program and plugin is a stand-in that records what it was
-- given, so nothing is opened and the clipboard of the machine is not touched. `gP` asks first; "no" makes no PDF. The
-- session, the lock of the cwd and the pause of the reveal are looked at in what the tree shows.
return {
  id = "filetree.tree-outside",
  title = "filetree.nvim: hand an entry to a program or plugin, session, cwd lock, reveal and reports",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  feature = "filetree.tree-outside",
  engine = "rpc",
  minit = "TESTS/minimal_init_sheet_files.lua",
  sizes = { { rows = 30, cols = 100 } },
  steps = {
    {
      lua = [[B.sent = {}
      local function record(what) return function(path) B.sent[#B.sent + 1] = what .. " " .. tostring(path) return true end end
      package.loaded["lib.nvim.cross.open_default"] = record("system")
      package.loaded["mdview"] = { open = function() record("mdview")(vim.api.nvim_buf_get_name(0)) end }
      package.loaded["pdfport"] = { can_create = function() return true end, create = function(o) record("pdf")(o.inputs[1]) o.__callback({ status = "ok", path = o.inputs[1] .. ".pdf" }) end }
      local system = vim.system
      vim.system = function(cmd, ...)
        if cmd[1]:match("viewer$") then -- by name or by the full path of $PATH
          record("viewer")(cmd[#cmd])
          return { wait = function() return { code = 0 } end }
        end
        return system(cmd, ...)
      end
      require("filetree.features.system.file_clipboard.backend").copy = function(paths, done)
        record("files")(paths[1])
        done(true, nil, #paths)
      end
      -- what was handed over, and forgotten
      function B.gave(what, rel)
        local last = B.sent[#B.sent]
        if not last or vim.fs.normalize(last) ~= what .. " " .. B.path(rel) then return false end
        B.sent = {}
        return true
      end
      B.start({
        files = { "docs/a.md", "docs/sub/b.md", "lua/c.lua", "main.md", "paper.pdf" },
        open = { "docs" },
        features = {
          mdview_open = { enabled = true }, source_switcher = { enabled = true }, pdf_create = { enabled = true }, hooks_api = { enabled = true },
          pdf_open = { enabled = true, default_mode = "system" },
          session = { enabled = true, auto_save = false, auto_restore = false },
          watcher_quarantine = { enabled = true }, size_info = { enabled = true }, git_status = { enabled = true },
          auto_reveal = { enabled = true, debounce_ms = 20 }, breadcrumbs = { enabled = true },
          open_with = { enabled = true, apps = { { name = "viewer", cmd = "viewer" } } },
        },
      })]],
      note = "a project, every program and plugin replaced",
    },
    { wait = [[B.ready() and B.shows("a.md main.md")]] },

    { lua = [[B.at("main.md")]] },
    { keys = "gy", note = "gy: the file itself on the clipboard" },
    { wait = [[B.gave("files", "main.md")]] },
    { keys = ":Filetree clipfiles<CR>", note = ":Filetree clipfiles" },
    { wait = [[B.gave("files", "main.md")]] },
    { keys = ":Filetree open system<CR>", note = ":Filetree open system" },
    { wait = [[B.gave("system", "main.md")]] },
    { keys = ":Filetree open app viewer<CR>", note = ":Filetree open app" },
    { wait = [[B.gave("viewer", "main.md")]] },
    { keys = "gM", note = "gM" },
    { wait = [[B.gave("mdview", "main.md")]] },
    { input = "gP", note = "gP" },
    { wait = [[B.ripe("Create a PDF from main.md?")]], timeout = 10000, note = "it asks" },
    { input = "n" },
    { wait = [[B.back()]] },
    { expect = [[#B.sent == 0]], note = "no PDF" },
    { input = "gP" },
    { wait = [[B.ripe("Create a PDF from main.md?")]], timeout = 10000 },
    { input = "y" },
    { wait = [[B.gave("pdf", "main.md")]] },
    { lua = [[B.at("paper.pdf")]] },
    { keys = "go", note = "go" },
    { wait = [[B.gave("system", "paper.pdf") or #B.opened > 0]] },

    -- the session
    { lua = [[B.focus()]] },
    { keys = ":Filetree session save<CR>", note = ":Filetree session save, docs is open" },
    { keys = "z" },
    { wait = [[B.shows("docs/", "a.md")]] },
    { keys = ":Filetree session restore<CR>", note = ":Filetree session restore" },
    { wait = [[B.shows("a.md")]], timeout = 5000, note = "docs is open again" },
    { keys = ":Filetree session clear<CR>", note = ":Filetree session clear" },
    { expect = [[B.heard("Session cleared")]] },
    { keys = "z" },
    { wait = [[B.shows("docs/", "a.md")]] },
    { keys = ":Filetree session restore<CR>" },
    { steady = 400 },
    { expect = [[B.shows("docs/", "a.md")]], note = "nothing to restore" },

    -- reveal
    { keys = ":Filetree reveal pause 60000<CR>", note = ":Filetree reveal pause" },
    { lua = [[vim.api.nvim_set_current_win(B.editor) vim.cmd("edit " .. "docs/sub/b.md")]] },
    { steady = 400 },
    { expect = [[B.shows("docs/", "b.md")]], note = "the tree stays as it is" },
    { keys = ":Filetree reveal<CR>", note = ":Filetree reveal" },
    { wait = [[B.shows("b.md")]], note = "asked for, it shows the file, paused or not" },
    { lua = [[vim.cmd("edit " .. "lua/c.lua")]] },
    { steady = 400 },
    { expect = [[B.shows("lua/", "c.lua")]], note = "the pause goes on" },
    { keys = ":Filetree reveal resume<CR>", note = ":Filetree reveal resume" },
    { lua = [[vim.cmd("edit " .. "main.md") vim.cmd("edit " .. "lua/c.lua")]] },
    { wait = [[B.shows("c.lua")]], timeout = 5000, note = "it follows again" },
    { keys = ":Filetree breadcrumbs update<CR>", note = ":Filetree breadcrumbs update" },
    { wait = [[vim.wo[B.editor].winbar:find("c.lua", 1, true) ~= nil]] },

    -- cwd
    {
      lua = [[vim.api.nvim_input(":Filetree cwd lock " .. vim.fn.fnameescape(B.path("lua")) .. "<CR>")]],
    },
    { wait = [[vim.fs.normalize(vim.fn.getcwd()) == B.path("lua")]] },
    { keys = ":Filetree cwd unlock<CR>" },
    { lua = [[vim.cmd.cd(vim.fn.fnameescape(B.dir)) B.adapter.set_root(B.dir)]] },
    { wait = [[B.shows("docs/")]] },
    { lua = [[B.at("docs")]] },
    { keys = ":Filetree cwd here<CR>", note = ":Filetree cwd here" },
    { wait = [[vim.fs.normalize(vim.fn.getcwd()) == B.path("docs")]] },
    { keys = ":Filetree cwd unlock<CR>" },
    { keys = ":Filetree cwd scope tab<CR>", note = ":Filetree cwd scope" },
    { keys = ":Filetree cwd status<CR>" },
    { expect = [[B.heard("scope:  tab")]] },
    { keys = ":Filetree cwd forget<CR>", note = ":Filetree cwd forget" },
    { expect = [[B.heard("forgot the saved") or B.heard("persistence is off")]] },

    -- opened on a path
    { lua = [[vim.api.nvim_input(":Filetree open " .. vim.fn.fnameescape(B.dir) .. "<CR>")]] },
    { wait = [[B.shows("docs/ main.md")]], note = ":Filetree open <folder>" },

    -- reports
    { lua = [[B.at("main.md")]] },
    { keys = ":Filetree hooks events<CR>", note = ":Filetree hooks events" },
    { expect = [[B.heard("ooks")]] },
    { keys = ":Filetree hooks clear<CR>", note = ":Filetree hooks clear" },
    { expect = [[B.heard("Hooks cleared")]] },
    { keys = ":Filetree handles<CR>", note = ":Filetree handles" },
    { expect = [[B.heard("handle")]] },
    { input = ":Filetree source debug<CR>", note = ":Filetree source debug" },
    { input = "<Esc>", note = 'the end of Neovim\'s "Press ENTER"' },
    { wait = [[vim.fn.execute("messages"):find("source_list_from", 1, true) ~= nil]] },
    { keys = ":Filetree health<CR>", note = ":Filetree health" },
    { wait = [[vim.bo.filetype == "checkhealth" and B.see("filetree.nvim")]], timeout = 10000 },
    { expect = [[vim.v.errmsg == ""]], note = "and nothing raised" },
  },
  manual = {
    "With neo-tree as the tree: `:Filetree handles` lists its real folder watchers",
  },
}
