-- Feature sheet: open the node under the cursor in the system's default application (`<leader>sm`).
-- Automated, in a child editor with a UI attached: the own tree on a project, the cursor on a file.
-- `lib.nvim.cross.open_default` starts rundll32.exe (Windows, also from WSL; explorer.exe on the workstation),
-- `open` (macOS) or `xdg-open` (Linux); all are recording stand-ins here, so no window opens (on Windows
-- testing.fake_redirect sends the start to its stand-in; it knows them by name, and lib.nvim names them with their
-- folder, which the sheet takes off). `<leader>sm` hands the file's path to the opener once and
-- says so in a message.
-- Left for a person: the real default application of a file type opening the file.
return {
  id = "filetree.system-open",
  title = "filetree.nvim: open the node under the cursor in the system's default application",
  task = "filetree.nvim/feature-filetree-system-open-als-sheet-statt-manual",
  feature = "filetree.system-open",
  engine = "rpc",
  sizes = { { rows = 16, cols = 80 } },
  fakes = { "rundll32", "explorer", "xdg-open", "open" },
  steps = {
    {
      lua = 'vim.g.mapleader = " "; vim.opt.shortmess:append("IAF"); vim.o.laststatus = 0; vim.o.ruler = false; vim.o.showmode = false; vim.o.swapfile = false; vim.g.have_nerd_font = false',
      note = "no intro, no status line, no icon font; the leader is space",
    },
    {
      lua = [[local work = vim.fs.normalize(vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname()))) .. "/so_" .. vim.uv.hrtime() .. "/proj"
      for _, rel in ipairs({ "docs/guide.md", "README.md" }) do
        local path = work .. "/" .. rel
        vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
        vim.fn.writefile({ "x" }, path)
      end
      vim.cmd.cd(vim.fn.fnameescape(work))
      _G.work = work
      _G.notes = {}
      local real_notify = vim.notify
      vim.notify = function(msg, level, opts)
        _G.notes[#_G.notes + 1] = tostring(msg)
        return real_notify(msg, level, opts)
      end
      _G.told = function(text)
        for _, note in ipairs(_G.notes) do
          if note:find(text, 1, true) then return true end
        end
        return false
      end
      -- the programs of Windows by their names: with the full path the real one would start and open a window
      local windows = require("lib.nvim.cross.open_default.windows")
      local argv = windows.argv
      windows.argv = function(...)
        local cmd, err, verbatim = argv(...)
        if cmd then cmd[1] = cmd[1]:match("[^/\\]+$") end
        return cmd, err, verbatim
      end
      ---Every start of an opener stand-in, in order.
      _G.calls = function()
        return require("testing.fake_programs").read(vim.env.TESTING_FAKES)
      end]],
      note = "a project with docs/guide.md and README.md; what is said and what the openers get is recorded",
    },
    {
      lua = [[require("filetree").setup({
        adapter = "native",
        native = { watch = false, group_empty_dirs = false },
        features = {
          file_watcher = { enabled = false },
          auto_reveal = { enabled = false },
          git_status = { enabled = false },
          open_with = { enabled = true },
        },
      })
      _G.adapter = require("filetree").adapter()
      _G.adapter.toggle_at("left", { dir = _G.work })
      _G.win = _G.adapter.get_winid()
      vim.api.nvim_set_current_win(_G.win)
      _G.adapter.expand_node({ path = _G.work .. "/docs" })
      vim.api.nvim_win_set_cursor(_G.win, { _G.adapter.get_node_line(_G.work .. "/docs/guide.md"), 0 })]],
      note = "the own tree on the left, docs open, the cursor on docs/guide.md",
    },
    {
      wait = "vim.api.nvim_get_current_win() == _G.win and _G.adapter.get_current_node() ~= nil",
      note = "the tree is drawn, the cursor in it",
    },
    { keys = " sm", note = "open the file in the default application" },
    { wait = "#_G.calls() == 1", timeout = 5000, note = "an opener is started once" },
    {
      expect = "vim.fs.normalize(_G.calls()[1].argv[#_G.calls()[1].argv]):lower() == (_G.work .. '/docs/guide.md'):lower()",
      note = "with the file as its last argument",
    },
    { wait = "_G.told('Opening: guide.md')", note = "the user is told" },
    { expect = "vim.v.errmsg == ''", note = "and nothing raised" },
  },
  manual = {
    "The real default application of a file type (PDF viewer, Word, ...) opens the file; the preview of `system_exts` and a PDF without pdfport go through the same opener",
  },
}
