-- Feature sheet: move the node under the cursor, or the marked ones, to the system trash (`d`), and undo
-- the last one (`U`).
-- Automated, in a child editor with a UI attached, with recording stand-ins for the trash programs of
-- every system (PowerShell on Windows, gio or trash-put on Linux, trash or osascript on macOS), so no
-- file really goes anywhere: two files marked with `m`, `d` hands both to ONE call of the trash program
-- (the batch), then `d` on a third file alone hands that one over. On Windows `U` asks PowerShell to
-- restore it from the Recycle Bin. A stand-in moves nothing, so the files stay and the outcome said
-- differs by system (Windows and Linux read their program's answer, macOS and Linux check the file is
-- gone): the sheet checks what is CALLED, not what the system does.
-- Left for a person: the real trash of each system, the file in it and back after `U`
-- (TESTS/live/trash_*.lua, TESTS/MANUAL.md).
return {
  id = "filetree.trash",
  title = "filetree.nvim: move nodes to the system trash (one process for a marked batch) and undo",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  feature = "filetree.trash",
  engine = "rpc",
  sizes = { { rows = 16, cols = 80 } },
  fakes = { "powershell", "gio", "trash-put", "trash", "osascript" },
  steps = {
    {
      lua = 'vim.opt.shortmess:append("IAF"); vim.o.laststatus = 0; vim.o.ruler = false; vim.o.showmode = false; vim.o.swapfile = false; vim.g.have_nerd_font = false; vim.o.cmdheight = 3',
      note = "no intro, no status line, no icon font",
    },
    {
      lua = [[local work = vim.fs.normalize(vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname()))) .. "/trash_" .. vim.uv.hrtime() .. "/proj"
      for _, rel in ipairs({ "old/first.log", "old/second.log", "old/third.log", "README.md" }) do
        local path = work .. "/" .. rel
        vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
        vim.fn.writefile({ "x" }, path)
      end
      vim.cmd.cd(vim.fn.fnameescape(work))
      _G.work = work
      -- recorded, not shown: the outcome reported for a stand-in differs by system, and a
      -- warning per file would stop the sheet at a hit-enter prompt
      _G.notes = {}
      vim.notify = function(msg)
        _G.notes[#_G.notes + 1] = tostring(msg)
      end
      ---Every call of a trash stand-in, in order, with its arguments joined.
      _G.calls = function()
        local out = {}
        for _, call in ipairs(require("testing.fake_programs").read(vim.env.TESTING_FAKES)) do
          out[#out + 1] = { program = call.program, args = table.concat(call.argv, " ") }
        end
        return out
      end
      ---The stand-in the trash of this system goes to.
      _G.program = vim.fn.has("win32") == 1 and "powershell" or vim.fn.has("mac") == 1 and "trash" or "gio"
      ---WSL does not batch: each path goes on its own (wslpath first for a Windows-side one).
      _G.batches = not require("filetree.util.platform").is_wsl()
      ---The calls that named `text`.
      _G.naming = function(text)
        local n = 0
        for _, call in ipairs(_G.calls()) do
          if call.program == _G.program and call.args:find(text, 1, true) then n = n + 1 end
        end
        return n
      end
      ---Put the cursor on a row of the tree.
      _G.cursor_on = function(rel)
        vim.api.nvim_win_set_cursor(_G.win, { _G.adapter.get_node_line(_G.work .. "/" .. rel), 0 })
      end]],
      note = "a project with three log files in old/; what is said and what the trash programs get is recorded",
    },
    {
      lua = [[require("filetree").setup({
        adapter = "native",
        native = { watch = false, group_empty_dirs = false },
        features = {
          file_watcher = { enabled = false },
          auto_reveal = { enabled = false },
          git_status = { enabled = false },
          marks = { enabled = true },
          trash = { enabled = true, confirm = false },
        },
      })
      _G.adapter = require("filetree").adapter()
      _G.adapter.toggle_at("left", { dir = _G.work })
      _G.win = _G.adapter.get_winid()
      vim.api.nvim_set_current_win(_G.win)
      _G.adapter.expand_node({ path = _G.work .. "/old" })]],
      note = "the own tree on the left with old/ open; trash without the question (confirm = false)",
    },
    {
      wait = "vim.api.nvim_get_current_win() == _G.win and _G.adapter.get_node_line(_G.work .. '/old/third.log') ~= nil",
      note = "the tree is drawn, the cursor in it",
    },
    { lua = "_G.cursor_on('old/first.log')" },
    { keys = "m", note = "mark first.log" },
    { lua = "_G.cursor_on('old/second.log')" },
    { keys = "m", note = "mark second.log" },
    {
      expect = "require('filetree.features.org.marks').count() == 2",
      note = "two nodes are marked",
    },
    { keys = "d", note = "trash the marked nodes" },
    { wait = "#_G.calls() >= 1", timeout = 10000, note = "the trash program is started" },
    {
      wait = "table.concat(_G.notes, ' '):find('/2 to trash', 1, true) ~= nil",
      timeout = 10000,
      note = "the outcome of the batch is said (moved n/2)",
    },
    {
      expect = "_G.naming('first.log') == 1 and _G.naming('second.log') == 1",
      note = "the system's trash program got each file once",
    },
    {
      expect = "not _G.batches or (#_G.calls() == 1 and _G.calls()[1].program == _G.program)",
      note = "in ONE call for both (not on WSL, which goes path by path)",
    },
    { lua = "require('filetree.features.org.marks').clear_all(); _G.cursor_on('old/third.log')" },
    { keys = "d", note = "trash third.log alone" },
    {
      wait = "_G.naming('third.log') == 1",
      timeout = 10000,
      note = "the trash program is started again, with third.log",
    },
    {
      wait = "table.concat(_G.notes, ' '):find('/1 to trash', 1, true) ~= nil",
      timeout = 10000,
      note = "the outcome is said (moved n/1)",
    },
    -- the stand-in left third.log where it was, so its old place is taken; where the trash checks that the file is
    -- gone, the delete counts as failed and there is nothing to undo, nor to ask. On Windows, where the restore is a
    -- program of its own, the entry of a delete that worked is written by hand
    {
      lua = "if vim.fn.has('win32') == 1 then local undo = require('filetree.features.fileops.trash.undo'); assert(undo.last() == nil); undo.record(_G.work .. '/old/third.log') end; _G.before_undo = #_G.notes; _G.asks = require('filetree.features.fileops.trash.undo').last() ~= nil",
    },
    { keys = "U", note = "undo the last trash while something lies at the old place" },
    {
      wait = "not _G.asks or vim.api.nvim_win_get_config(0).relative ~= ''",
      timeout = 10000,
      note = "U asks whether to replace it",
    },
    { lua = "if _G.asks then vim.api.nvim_input('<CR>') end", note = "the focused answer is No" },
    {
      wait = "not _G.asks or table.concat(_G.notes, ' '):find('Not restored', 1, true) ~= nil",
      timeout = 10000,
      note = "nothing was restored, and it is said",
    },
    {
      expect = "vim.fn.filereadable(_G.work .. '/old/third.log') == 1 and (not _G.asks or require('filetree.features.fileops.trash.undo').last() ~= nil)",
      note = "what lies there stays, and so does the undo entry",
    },
    {
      lua = "vim.fn.delete(_G.work .. '/old/third.log'); vim.api.nvim_set_current_win(_G.win); _G.before_undo = #_G.notes",
      note = "the place is free, as after a real delete",
    },
    { keys = "U", note = "undo the last trash" },
    {
      wait = "#_G.notes > _G.before_undo",
      timeout = 10000,
      note = "U says how the restore went (on Windows PowerShell was asked to bring third.log back from the Recycle Bin)",
    },
    {
      wait = "vim.fn.has('win32') == 0 or _G.naming('third.log') == 2",
      timeout = 10000,
      note = "on Windows the restore asked PowerShell about third.log a second time (read() records the script's `&` and `|` now that testing.fake_redirect sends the start to the stand-in)",
    },
    { expect = "vim.v.errmsg == ''", note = "and nothing raised" },
  },
  manual = {
    "On Linux and macOS with the real trash: d moves the file there, U brings it back to where it was (Windows: the sheet filetree.trash-real)",
  },
}
