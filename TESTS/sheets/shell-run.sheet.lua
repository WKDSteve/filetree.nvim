-- Feature sheet: run a shell command in the folder of the node under the cursor (key `i`).
-- Automated, in a child editor with a UI attached: the own tree on a project, the cursor on a file in
-- a folder. `i` asks for a command, naming the folder; the command typed runs in a terminal split
-- below with that folder as its working directory, and its output is there.
-- A script that asks for a name is answered in the split, which closes by itself after exit 0
-- (`close_on_ok`, on by default) and stays after exit 3.
return {
  id = "filetree.shell-run",
  title = "filetree.nvim: run a shell command in the folder of the node under the cursor",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  feature = "filetree.shell-run",
  engine = "rpc",
  sizes = { { rows = 20, cols = 80 } },
  steps = {
    {
      lua = 'vim.opt.shortmess:append("IAF"); vim.o.laststatus = 0; vim.o.ruler = false; vim.o.showmode = false; vim.o.swapfile = false; vim.g.have_nerd_font = false',
      note = "no intro, no status line, no icon font",
    },
    {
      lua = [[if vim.fn.has("win32") == 1 then
        vim.o.shell = "cmd.exe"
        vim.o.shellcmdflag = "/s /c"
        vim.o.shellquote = ""
        vim.o.shellxquote = '"'
      else
        vim.o.shell = "sh"
        vim.o.shellcmdflag = "-c"
      end]],
      note = "the platform's plain shell: an inherited $SHELL (Git Bash on Windows) may not fit the editor's flags",
    },
    {
      lua = [[local work = vim.fs.normalize(vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname()))) .. "/sh_" .. vim.uv.hrtime() .. "/proj"
      for _, rel in ipairs({ "tools/build.txt", "README.md" }) do
        local path = work .. "/" .. rel
        vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
        vim.fn.writefile({ "x" }, path)
      end
      vim.cmd.cd(vim.fn.fnameescape(work))
      _G.work = work
      ---The text of the terminal buffer the command runs in, "" while there is none.
      _G.term_text = function()
        for _, buf in ipairs(vim.api.nvim_list_bufs()) do
          if vim.bo[buf].buftype == "terminal" then
            return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
          end
        end
        return ""
      end]],
      note = "a project with tools/build.txt and README.md",
    },
    {
      lua = [[require("filetree").setup({
        adapter = "native",
        native = { watch = false, group_empty_dirs = false },
        features = {
          file_watcher = { enabled = false },
          auto_reveal = { enabled = false },
          git_status = { enabled = false },
          shell_run = { enabled = true, close_on_ok = false },
        },
      })
      _G.adapter = require("filetree").adapter()
      _G.adapter.toggle_at("left", { dir = _G.work })
      _G.win = _G.adapter.get_winid()
      vim.api.nvim_set_current_win(_G.win)
      _G.adapter.expand_node({ path = _G.work .. "/tools" })
      vim.api.nvim_win_set_cursor(_G.win, { _G.adapter.get_node_line(_G.work .. "/tools/build.txt"), 0 })]],
      note = "the own tree on the left, tools open, the cursor on tools/build.txt (the split stays open)",
    },
    {
      wait = "vim.api.nvim_get_current_win() == _G.win and _G.adapter.get_current_node() ~= nil",
      note = "the tree is drawn, the cursor in it",
    },
    { input = "i", note = "ask for a command (input: the prompt opens in insert mode)" },
    { wait = "vim.fn.mode() == 'i'", note = "the prompt takes input" },
    {
      input = "echo filetree-shell-ok\r",
      note = "type a command every shell knows (cmd, sh, PowerShell), and run it",
    },
    {
      wait = "_G.term_text():find('filetree%-shell%-ok') ~= nil",
      timeout = 10000,
      note = "its output is in the terminal split",
    },
    {
      expect = [[(function()
        for _, buf in ipairs(vim.api.nvim_list_bufs()) do
          if vim.bo[buf].buftype == "terminal" then
            local job = vim.b[buf].terminal_job_id
            return job ~= nil
          end
        end
        return false
      end)()]],
      note = "the split is a terminal of its own",
    },

    -- an interactive command, and the split closing by itself
    {
      lua = [[for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        if vim.bo[buf].buftype == "terminal" then vim.api.nvim_buf_delete(buf, { force = true }) end
      end
      require("filetree.features.system.shell_run").setup({ enabled = true }, _G.adapter)
      _G.wins = #vim.api.nvim_list_wins()
      vim.fn.writefile(vim.fn.has("win32") == 1
        and { "@echo off", "set /p ANSWER=who-asks:", "echo got-%ANSWER%>answer.txt", "exit /b %1" }
        or { "printf who-asks:", "read ANSWER", 'echo "got-$ANSWER" > answer.txt', 'exit "$1"' },
        _G.work .. "/tools/ask.cmd")
      _G.ask = vim.fn.has("win32") == 1 and "ask.cmd " or "sh ask.cmd "
      _G.answer = function()
        local f = io.open(_G.work .. "/tools/answer.txt")
        local t = f and f:read("a") or ""
        if f then f:close() end
        return t
      end
      vim.api.nvim_set_current_win(_G.win)]],
      note = "the defaults of the feature (close_on_ok), and a script in tools/ that asks for a name and exits with its argument",
    },
    { input = "i" },
    { wait = "vim.fn.mode() == 'i'" },
    { lua = 'vim.api.nvim_input(_G.ask .. "0<CR>")' },
    { wait = "_G.term_text():find('who%-asks') ~= nil", timeout = 10000, note = "the script asks" },
    { input = "i", note = "into terminal mode, as in every terminal window" },
    { wait = "vim.fn.mode() == 't'", note = "the split takes input" },
    { input = "anna\r", note = "answer it" },
    {
      wait = "_G.answer():find('got%-anna') ~= nil",
      timeout = 10000,
      note = "the script got the answer",
    },
    {
      wait = "#vim.api.nvim_list_wins() == _G.wins",
      timeout = 10000,
      note = "exit 0: the split closes by itself",
    },
    { lua = "vim.api.nvim_set_current_win(_G.win)" },
    { input = "i" },
    { wait = "vim.fn.mode() == 'i'" },
    { lua = 'vim.api.nvim_input(_G.ask .. "3<CR>")' },
    { wait = "_G.term_text():find('who%-asks') ~= nil", timeout = 10000 },
    { input = "i" },
    { input = "bert\r" },
    { wait = "_G.answer():find('got%-bert') ~= nil", timeout = 10000 },
    { steady = 1000, timeout = 8000 },
    {
      expect = "#vim.api.nvim_list_wins() == _G.wins + 1",
      note = "exit 3: the split stays, with its output",
    },
  },
}
