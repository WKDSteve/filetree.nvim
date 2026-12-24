-- Feature sheet: a mail file in the tree goes to the system's default application, a text file with the same
-- extension does not. Outlook writes `.msg` and `.oft` as OLE compound files; ROS message files are `.msg` too and
-- are text. In the own tree, typed: `<CR>` and `<Tab>` on a mail (its header is made here, no real mail) start one
-- opener each; `<CR>` on `Pose.msg` opens the text beside the tree and starts nothing. The openers are recording
-- stand-ins, as in system-open.sheet.lua.
-- Left for a person: Outlook showing a real mail.
return {
  id = "filetree.system-open-mail",
  title = "filetree.nvim: a .msg of Outlook opens outside, a .msg with text in the editor",
  feature = "filetree.system-open",
  engine = "rpc",
  sizes = { { rows = 16, cols = 100 } },
  fakes = { "rundll32", "explorer", "xdg-open", "open" },
  steps = {
    {
      lua = [[if vim.fn.has("win32") == 1 or vim.fn.has("wsl") == 1 then
        local path = vim.fn.getcwd() .. "/TESTS/sheets/fixtures/windows_stand_in_argv.lua"
        assert(load(table.concat(vim.fn.readfile(path), "\n"), "=windows stand-in argv"))({ "rundll32", "explorer" })
      end]],
      note = "Windows and WSL: the programs of Windows reach their stand-in, or do not start",
    },
    {
      lua = [[vim.opt.shortmess:append("IAF"); vim.o.laststatus = 0; vim.o.ruler = false; vim.o.swapfile = false; vim.g.have_nerd_font = false
      _G.work = vim.fs.normalize(vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname()))) .. "/mail_" .. vim.uv.hrtime()
      vim.fn.mkdir(_G.work, "p")
      _G.write = function(name, bytes)
        local fd = assert(io.open(_G.work .. "/" .. name, "wb"))
        fd:write(bytes)
        fd:close()
      end
      _G.write("-Angebot für 100%.msg", "\208\207\017\224\161\177\026\225" .. ("\0"):rep(504))
      _G.write("Pose.msg", "float64 x\nfloat64 y\n")
      vim.cmd.cd(vim.fn.fnameescape(_G.work))
      _G.calls = function()
        return require("testing.fake_programs").read(vim.env.TESTING_FAKES)
      end]],
      note = "a folder with a mail and a ROS message file",
    },
    {
      lua = [[require("filetree").setup({
        adapter = "native",
        native = { watch = false },
        features = {
          file_watcher = { enabled = false },
          auto_reveal = { enabled = false },
          git_status = { enabled = false },
          close_on_open = { enabled = false },
        },
      })
      _G.tree = require("filetree").adapter()
      _G.tree.toggle_at("left", { dir = _G.work })
      _G.on = function(name)
        vim.api.nvim_set_current_win(_G.tree.get_winid())
        vim.api.nvim_win_set_cursor(0, { _G.tree.get_node_line(_G.work .. "/" .. name), 0 })
      end
      _G.beside = function()
        for _, win in ipairs(vim.api.nvim_list_wins()) do
          if win ~= _G.tree.get_winid() then
            return table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false), "\n")
          end
        end
      end]],
      note = "the own tree on the left",
    },
    { wait = [[tree.get_node_line(work .. "/Pose.msg") ~= nil]], note = "the tree is drawn" },
    { lua = [[on("-Angebot für 100%.msg")]], note = "the cursor on the mail" },
    { keys = "<CR>" },
    { wait = "#calls() == 1", timeout = 5000, note = "<CR>: one opener is started" },
    {
      expect = [[vim.fs.basename(vim.fs.normalize(calls()[1].argv[#calls()[1].argv], { expand_env = false })) == "-Angebot für 100%.msg"]],
      note = "with the mail",
    },
    { keys = "<Tab>" },
    { wait = "#calls() == 2", timeout = 5000, note = "<Tab> does the same" },
    { lua = [[on("Pose.msg")]], note = "the cursor on the text file" },
    { keys = "<CR>" },
    {
      wait = [[beside() == "float64 x\nfloat64 y"]],
      note = "<CR>: the text is shown beside the tree",
    },
    { expect = "#calls() == 2", note = "and nothing is started" },
    { expect = "vim.v.errmsg == ''", note = "nothing raised" },
  },
}
