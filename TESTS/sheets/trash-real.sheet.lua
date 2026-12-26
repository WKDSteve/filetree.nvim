-- The REAL Recycle Bin of Windows behind `d` and `U` (task filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor):
-- what `filetree.trash` checks with stand-ins, here with the real PowerShell. A file goes there and comes back to its
-- place; `U` returns at once and the row is back without a refresh; two deleted one after the other come back with two
-- quick `U`, the last one first; ten marked files are one start of PowerShell, and the editor does not stand still
-- meanwhile. Everything trashed is the sheet's own and is restored at the end, so nothing stays in the bin.
-- No `feature` (`filetree.trash` has its sheet): skipped on every other system.
-- It uses the real Recycle Bin of whoever runs it, so it runs only when asked for: set `FILETREE_REAL_TRASH=1`.
return {
  id = "filetree.trash-real",
  title = "filetree.nvim: d and U with the real Recycle Bin of Windows",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  engine = "rpc",
  sizes = { { rows = 24, cols = 100 } },
  requires = {
    {
      lua = [[vim.env.FILETREE_REAL_TRASH == "1"]],
      reason = "uses the real Recycle Bin: set FILETREE_REAL_TRASH=1 to run it",
    },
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
      -- names nobody else has in the bin, and a text per file that only this run writes
      _G.tag = "ftsheet" .. vim.uv.hrtime()
      _G.name = function(n) return _G.tag .. "-" .. n end
      _G.text = function(rel) return _G.tag .. " text of " .. rel end
      local files = { _G.name("one.log"), _G.name("two.log"), _G.name("three.log") }
      for i = 0, 9 do files[#files + 1] = _G.name("many" .. i .. ".txt") end
      for _, n in ipairs(files) do vim.fn.writefile({ _G.text(n) }, work .. "/" .. n) end
      -- the same name as one of them, from another folder
      vim.fn.mkdir(work .. "/sub", "p")
      vim.fn.writefile({ _G.text("sub/" .. _G.name("two.log")) }, work .. "/sub/" .. _G.name("two.log"))
      vim.cmd.cd(vim.fn.fnameescape(work))
      _G.work = work
      _G.notes = {}
      vim.notify = function(msg) _G.notes[#_G.notes + 1] = tostring(msg) end
      _G.said = function(text) return table.concat(_G.notes, "\n"):find(text, 1, true) ~= nil end
      _G.there = function(rel) return vim.uv.fs_stat(work .. "/" .. rel) ~= nil end
      -- back with its own text: a file of that name with another text is somebody else's
      _G.back = function(rel) return _G.there(rel) and vim.fn.readfile(work .. "/" .. rel)[1] == _G.text(rel) end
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
      note = "a folder of files with names of their own in the own tree; the starts of PowerShell are counted",
    },
    {
      wait = [[_G.row(_G.name("one.log")) ~= nil and _G.row(_G.name("many9.txt")) ~= nil]],
      timeout = 5000,
    },

    { lua = [[_G.on(_G.name("one.log"))]] },
    { keys = "d", note = "d on a file" },
    {
      wait = [[not _G.there(_G.name("one.log")) and _G.said("1/1 to trash")]],
      timeout = 20000,
      note = "it is gone from the folder",
    },
    { lua = "_G.watch()" },
    { keys = "U", note = "U" },
    {
      wait = [[_G.back(_G.name("one.log")) and _G.said("Restored: ")]],
      timeout = 20000,
      note = "it is back at its place, with its text: it was in the Recycle Bin",
    },
    {
      wait = [[_G.row(_G.name("one.log")) ~= nil]],
      timeout = 5000,
      note = "and its row is back without a refresh",
    },
    {
      expect = [[_G.gap < 700 or error("the editor stood still for " .. _G.gap .. " ms", 0)]],
      note = "the editor went on while PowerShell worked",
    },

    {
      lua = [[local rel = "sub/" .. _G.name("two.log")
      local path = _G.work .. "/" .. rel
      local undo = require("filetree.features.fileops.trash.undo")
      local before = undo.before(path)
      _G.other = rel
      require("filetree.features.fileops.trash.platform").send(path, function(r)
        _G.other_entry = r.ok and {
          platform = "windows", name = vim.fs.basename(path), original_path = path,
          since = before.since, till = os.time(),
        } or nil
      end)]],
      note = "a file of another folder with the name of the next one goes to the bin first",
    },
    { wait = [[_G.other_entry ~= nil and not _G.there(_G.other)]], timeout = 20000 },
    { lua = [[_G.notes = {}; _G.on(_G.name("two.log"))]] },
    { keys = "d", note = "two files, one after the other" },
    { wait = [[not _G.there(_G.name("two.log")) and _G.said("1/1 to trash")]], timeout = 20000 },
    { lua = [[_G.notes = {}; _G.on(_G.name("three.log"))]] },
    { keys = "d" },
    { wait = [[not _G.there(_G.name("three.log")) and _G.said("1/1 to trash")]], timeout = 20000 },
    { lua = "_G.notes = {}" },
    { keys = "UU", note = "U U, quickly" },
    {
      wait = [[_G.back(_G.name("two.log")) and _G.back(_G.name("three.log"))]],
      timeout = 30000,
      note = "both are back, each with its own text",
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
      expect = [[not _G.there(_G.other)]],
      note = "the file of the same name from the other folder was not taken for it",
    },
    {
      lua = [[require("filetree.features.fileops.trash.undo").restore(_G.other_entry, function() end)]],
      note = "that one comes back as well",
    },
    {
      wait = [[_G.back(_G.other)]],
      timeout = 20000,
      note = "to its own folder, with its own text",
    },

    {
      lua = [[local top = _G.work .. "/" .. _G.name("deep")
      local dir = top
      while #dir < 215 do dir = dir .. "/" .. ("n"):rep(40) end
      vim.fn.mkdir(dir, "p")
      _G.deep = dir .. "/" .. ("f"):rep(260 - #dir - 1)
      vim.fn.writefile({ "deep" }, _G.deep)
      require("filetree.features.fileops.trash.guard").send({ top }, function(r) _G.deep_said = r[1] end)]],
      note = "a folder with a file whose path has 260 characters",
    },
    { wait = [[_G.deep_said ~= nil]], timeout = 20000 },
    {
      expect = [[_G.deep_said.no_trash == "unsure" and vim.uv.fs_stat(_G.deep) ~= nil]],
      note = "Windows would delete it for good: it stays",
    },

    {
      lua = [[_G.notes = {}
      for i = 0, 9 do _G.on(_G.name("many" .. i .. ".txt")); vim.api.nvim_feedkeys("m", "xm", false) end]],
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
      wait = [[(function() for i = 0, 9 do if not _G.back(_G.name("many" .. i .. ".txt")) then return false end end return true end)()]],
      timeout = 60000,
      note = "all ten are back with their own text, nothing of the sheet stays in the bin",
    },
  },
}
