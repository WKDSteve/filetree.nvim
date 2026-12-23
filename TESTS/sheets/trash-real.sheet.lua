-- The REAL Recycle Bin of Windows behind `d` and `U` (task filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor):
-- what `filetree.trash` checks with stand-ins, here with the real PowerShell. A file goes there and comes back to its
-- place; `U` returns at once and the row is back without a refresh; two deleted one after the other come back with two
-- quick `U`, the last one first; ten marked files are one start of PowerShell, and the editor does not stand still
-- meanwhile. Everything trashed is the sheet's own and is restored at the end, so nothing stays in the bin.
-- No `feature` (`filetree.trash` has its sheet): skipped on every other system.
return {
  id = "filetree.trash-real",
  title = "filetree.nvim: d and U with the real Recycle Bin of Windows",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  engine = "rpc",
  sizes = { { rows = 24, cols = 100 } },
  requires = {
    { lua = [[vim.fn.has("win32") == 1]], reason = "the Recycle Bin is Windows'" },
    { lua = [[vim.fn.executable("powershell") == 1]], reason = "no PowerShell" },
    {
      lua = [[(vim.env.CI or "") == "" or vim.env.CI == "false"]],
      reason = "a hosted runner has no Recycle Bin PowerShell can restore from (the first run there: step 8 timed out)",
    },
  },
  steps = {
    {
      lua = [[vim.opt.shortmess:append("IAF"); vim.o.laststatus = 0; vim.o.swapfile = false; vim.g.have_nerd_font = false; vim.o.cmdheight = 3
      local work = vim.fs.normalize(vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname()))) .. "/trash_" .. vim.uv.hrtime() .. "/proj"
      vim.fn.mkdir(work, "p")
      for _, n in ipairs({ "one", "two", "three" }) do vim.fn.writefile({ n }, work .. "/" .. n .. ".log") end
      for i = 0, 9 do vim.fn.writefile({ "m" .. i }, work .. "/many" .. i .. ".txt") end
      vim.cmd.cd(vim.fn.fnameescape(work))
      _G.work = work
      _G.notes = {}
      vim.notify = function(msg) _G.notes[#_G.notes + 1] = tostring(msg) end
      _G.said = function(text) return table.concat(_G.notes, "\n"):find(text, 1, true) ~= nil end
      _G.there = function(rel) return vim.uv.fs_stat(work .. "/" .. rel) ~= nil end
      -- the starts of PowerShell
      _G.starts = 0
      local system = vim.system
      vim.system = function(cmd, ...)
        if type(cmd) == "table" and tostring(cmd[1]):lower():find("powershell", 1, true) then _G.starts = _G.starts + 1 end
        return system(cmd, ...)
      end
      require("filetree").setup({
        adapter = "native",
        native = { group_empty_dirs = false },
        features = {
          git_status = { enabled = false },
          marks = { enabled = true },
          trash = { enabled = true, confirm = false },
        },
      })
      _G.adapter = require("filetree").adapter()
      _G.adapter.toggle_at("left", { dir = work })
      _G.win = _G.adapter.get_winid()
      vim.api.nvim_set_current_win(_G.win)
      _G.row = function(rel) return _G.adapter.get_node_line(work .. "/" .. rel) end
      _G.on = function(rel) vim.api.nvim_win_set_cursor(_G.win, { assert(_G.row(rel), rel), 0 }) end
      -- the longest time between two ticks of a 20 ms timer: how long the editor stood still
      _G.gap, _G.last = 0, vim.uv.now()
      _G.watch = function() vim.uv.update_time(); _G.gap, _G.last = 0, vim.uv.now() end
      vim.uv.new_timer():start(0, 20, vim.schedule_wrap(function()
        vim.uv.update_time()
        _G.gap, _G.last = math.max(_G.gap, vim.uv.now() - _G.last), vim.uv.now()
      end))]],
      note = "a folder of 13 files in the own tree; the starts of PowerShell are counted",
    },
    { wait = [[_G.row("one.log") ~= nil and _G.row("many9.txt") ~= nil]], timeout = 5000 },

    { lua = [[_G.on("one.log")]] },
    { keys = "d", note = "d on a file" },
    {
      wait = [[not _G.there("one.log") and _G.said("1/1 to trash")]],
      timeout = 20000,
      note = "it is gone from the folder",
    },
    { lua = "_G.watch()" },
    { keys = "U", note = "U" },
    {
      wait = [[_G.there("one.log") and vim.fn.readfile(_G.work .. "/one.log")[1] == "one" and _G.said("Restored: ")]],
      timeout = 20000,
      note = "it is back at its place, with its text: it was in the Recycle Bin",
    },
    {
      wait = [[_G.row("one.log") ~= nil]],
      timeout = 5000,
      note = "and its row is back without a refresh",
    },
    {
      expect = [[_G.gap < 700 or error("the editor stood still for " .. _G.gap .. " ms", 0)]],
      note = "the editor went on while PowerShell worked",
    },

    { lua = [[_G.notes = {}; _G.on("two.log")]] },
    { keys = "d", note = "two files, one after the other" },
    { wait = [[not _G.there("two.log") and _G.said("1/1 to trash")]], timeout = 20000 },
    { lua = [[_G.notes = {}; _G.on("three.log")]] },
    { keys = "d" },
    { wait = [[not _G.there("three.log") and _G.said("1/1 to trash")]], timeout = 20000 },
    { lua = "_G.notes = {}" },
    { keys = "UU", note = "U U, quickly" },
    {
      wait = [[_G.there("two.log") and _G.there("three.log")]],
      timeout = 30000,
      note = "both are back",
    },
    {
      wait = [[(function()
        local all = table.concat(_G.notes, "\n")
        local a, b = all:find("Restored: [^\n]*three.log"), all:find("Restored: [^\n]*two.log")
        return a ~= nil and b ~= nil and a < b
      end)()]],
      timeout = 5000,
      note = "the one deleted last came first",
    },

    {
      lua = [[_G.notes = {}
      for i = 0, 9 do _G.on("many" .. i .. ".txt"); vim.api.nvim_feedkeys("m", "xm", false) end]],
      note = "mark ten files",
    },
    { expect = [[require("filetree.features.org.marks").count() == 10]] },
    { lua = [[_G.starts = 0; _G.watch()]] },
    { keys = "d", note = "d on the ten" },
    { wait = [[_G.said("10/10 to trash")]], timeout = 30000, note = "all ten went" },
    {
      expect = [[_G.starts == 1 or error(_G.starts .. " starts", 0)]],
      note = "with one start of PowerShell",
    },
    {
      expect = [[_G.gap < 700 or error("the editor stood still for " .. _G.gap .. " ms", 0)]],
      note = "and the tree did not stop per file",
    },
    { keys = "UUUUUUUUUU", note = "put them back" },
    {
      wait = [[(function() for i = 0, 9 do if not _G.there("many" .. i .. ".txt") then return false end end return true end)()]],
      timeout = 60000,
      note = "all ten are back, nothing of the sheet stays in the bin",
    },
  },
}
