-- Feature sheet: what a sparse checkout leaves out, in the own tree (keys `l`, `<CR>`, `d`, `gc`).
-- Automated, in a child editor with a UI attached, git run for real: a repository of which only `keep` is checked
-- out. `off` stands in the tree all the same; `l` opens it, `<CR>` on a file shows it from HEAD without writing it
-- to disk, `d` on it says that there is no file. `gc` asks, `c` and Enter leave everything as it is; asked again
-- and answered with `y`, the folder is there and `keep` still is.
-- Left for a person: how well the dimmed entries read in one's own colours, and a large repository.
return {
  id = "filetree.native-sparse-checkout",
  title = "filetree.nvim: what a sparse checkout leaves out, looked at and checked out from the own tree",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  feature = "filetree.native-sparse-checkout",
  engine = "rpc",
  sizes = { { rows = 20, cols = 80 } },
  steps = {
    {
      lua = 'vim.opt.shortmess:append("IAF"); vim.o.laststatus = 0; vim.o.ruler = false; vim.o.showmode = false; vim.o.swapfile = false; vim.g.have_nerd_font = false; vim.o.cmdheight = 3',
      note = "no intro, no status line, no icon font",
    },
    {
      lua = [[local work = vim.fs.normalize(vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname()))) .. "/sparse_" .. vim.uv.hrtime() .. "/repo"
      vim.fn.mkdir(work .. "/keep", "p")
      vim.fn.mkdir(work .. "/off", "p")
      vim.fn.writefile({ "kept" }, work .. "/keep/here.txt")
      vim.fn.writefile({ "text from HEAD" }, work .. "/off/gone.txt")
      local function git(...)
        local res = vim.system({ "git", "-c", "user.name=sheet", "-c", "user.email=sheet@example.test", "-c", "commit.gpgsign=false", ... }, { cwd = work, text = true }):wait()
        assert(res.code == 0, table.concat({ ... }, " ") .. ": " .. (res.stderr or ""))
      end
      git("init", "-q")
      git("add", ".")
      git("commit", "-q", "-m", "first")
      git("sparse-checkout", "set", "--cone", "keep")
      vim.cmd.cd(vim.fn.fnameescape(work))
      _G.work = work
      ---Is it on disk?
      _G.there = function(rel)
        return vim.uv.fs_lstat(work .. "/" .. rel) ~= nil
      end
      ---The line number of an entry in the tree, nil when it is not shown.
      _G.line_of = function(name)
        for i, line in ipairs(vim.api.nvim_buf_get_lines(_G.adapter.get_bufnr(), 0, -1, false)) do
          if line:find(name, 1, true) then return i end
        end
      end
      _G.at = function(name)
        vim.api.nvim_set_current_win(_G.adapter.get_winid())
        vim.api.nvim_win_set_cursor(0, { assert(_G.line_of(name), name), 0 })
      end
      ---Is `text` on the screen (a dialog, a message)?
      _G.screen = function(text)
        vim.cmd.redraw()
        for row = 1, vim.o.lines do
          local line = {}
          for col = 1, vim.o.columns do
            line[#line + 1] = vim.fn.screenstring(row, col)
          end
          if table.concat(line):find(text, 1, true) then return true end
        end
        return false
      end
      _G.said = {}
      local notify = vim.notify
      vim.notify = function(msg, ...)
        _G.said[#_G.said + 1] = tostring(msg)
        return notify(msg, ...)
      end
      _G.heard = function(text)
        return table.concat(_G.said, "\n"):find(text, 1, true) ~= nil
      end]],
      note = "a repository with the folders keep and off, of which only keep is checked out",
    },
    {
      lua = [[require("filetree").setup({
        adapter = "native",
        native = { watch = false },
        features = {
          file_watcher = { enabled = false },
          auto_reveal = { enabled = false },
          git_status = { enabled = false },
          trash = { enabled = true },
        },
      })
      _G.adapter = require("filetree").adapter()
      _G.adapter.toggle_at("left", { dir = _G.work })]],
      note = "the own tree on the left",
    },
    {
      wait = "_G.line_of('off/') ~= nil and _G.line_of('keep/') ~= nil",
      timeout = 10000,
      note = "off stands in the tree beside keep",
    },
    { expect = "not _G.there('off')", note = "... and is not on disk" },
    { lua = "_G.at('off/')", note = "the cursor on off" },
    { keys = "l", note = "open it" },
    { wait = "_G.line_of('gone.txt') ~= nil", note = "its file is shown" },
    { lua = "_G.at('gone.txt')", note = "the cursor on the file" },
    { keys = "d", note = "delete it" },
    {
      wait = "_G.heard('gone.txt is not checked out')",
      note = "refused: there is no file",
    },
    { keys = "<CR>", note = "look at it" },
    {
      wait = "vim.api.nvim_buf_get_lines(0, 0, -1, false)[1] == 'text from HEAD'",
      timeout = 10000,
      note = "the text from HEAD, in an editor window",
    },
    { keys = ":w! off.txt<CR>", note = "try to write it to a file" },
    { wait = "_G.heard('not written: this is')", note = "refused" },
    {
      expect = "not _G.there('off.txt') and not _G.there('off')",
      note = "nothing was written",
    },
    { lua = "vim.v.errmsg = ''; _G.at('off/')", note = "the cursor on off again" },
    { keys = "gc", note = "check it out" },
    { wait = "_G.screen('Check out off/?')", timeout = 10000, note = "the question" },
    { lua = "_G.asked_at = vim.uv.hrtime()", note = "a key counts after half a second" },
    { wait = "(vim.uv.hrtime() - _G.asked_at) / 1e6 > 700", note = "that is over" },
    { keys = "c", note = "the letter of Cancel" },
    { wait = "not _G.screen('Check out off/?')", note = "it is gone" },
    { expect = "not _G.there('off')", note = "and nothing happened" },
    { lua = "_G.at('off/')", note = "once more" },
    { keys = "gc", note = "check it out" },
    { wait = "_G.screen('Check out off/?')", timeout = 10000, note = "the question" },
    { lua = "_G.asked_at = vim.uv.hrtime()", note = "Enter counts after half a second, too" },
    { wait = "(vim.uv.hrtime() - _G.asked_at) / 1e6 > 700", note = "that is over" },
    { keys = "<CR>", note = "Enter takes what is focused: Cancel" },
    { wait = "not _G.screen('Check out off/?')", note = "it is gone" },
    { expect = "not _G.there('off')", note = "and nothing happened" },
    { lua = "_G.at('off/')", note = "a third time" },
    { keys = "gc", note = "check it out" },
    { wait = "_G.screen('Check out off/?')", timeout = 10000, note = "the question" },
    { lua = "_G.asked_at = vim.uv.hrtime()", note = "a letter counts after half a second" },
    { wait = "(vim.uv.hrtime() - _G.asked_at) / 1e6 > 700", note = "that is over" },
    { keys = "y", note = "yes" },
    {
      wait = "_G.there('off/gone.txt') and _G.heard('1 file(s) checked out')",
      timeout = 10000,
      note = "the folder is there",
    },
    { expect = "_G.there('keep/here.txt')", note = "keep still is" },
    { expect = "vim.v.errmsg == ''", note = "and nothing raised" },
  },
  manual = {
    "In your own colours: a hidden entry is told from one that is there at a glance",
  },
}
