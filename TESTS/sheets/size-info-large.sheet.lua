-- The size column of the own tree on a large folder (task filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor):
-- what `filetree.size-info` shows on two files, here on a folder of 20000. Its size is added up in a process of its
-- own (PowerShell on Windows, `du` elsewhere), so it comes later; until then the tree goes on: a 10 ms timer never
-- waits long for its turn, and `j` moves the cursor. No helper process.
-- No `feature` (`filetree.size-info` has its sheet). Left for a person: the same with the helper process.
return {
  id = "filetree.size-info-large",
  title = "filetree.nvim: the tree goes on while the size of a large folder is added up",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  engine = "rpc",
  sizes = { { rows = 16, cols = 80 } },
  requires = {
    {
      lua = [[(vim.env.CI or "") == "" or vim.env.CI == "false"]],
      reason = "measures how long the editor stands still: a hosted runner says nothing about that",
    },
  },
  steps = {
    {
      lua = [[vim.opt.shortmess:append("IAF"); vim.o.laststatus = 0; vim.o.swapfile = false; vim.g.have_nerd_font = false
      local work = vim.fs.normalize(vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname()))) .. "/large_" .. vim.uv.hrtime() .. "/proj"
      vim.fn.mkdir(work, "p")
      for d = 1, 100 do
        local dir = ("%s/box/large/d%03d"):format(work, d)
        vim.fn.mkdir(dir, "p")
        for i = 1, 200 do
          local fd = assert(io.open(("%s/f%03d.txt"):format(dir, i), "wb"))
          fd:write(("x"):rep(1024))
          fd:close()
        end
      end
      vim.fn.writefile({ "x" }, work .. "/README.md")
      vim.cmd.cd(vim.fn.fnameescape(work))
      _G.work = work
      -- the longest time between two ticks of a 10 ms timer: how long the editor stood still
      _G.watch = function()
        vim.uv.update_time()
        _G.gap, _G.last = 0, vim.uv.now()
        vim.uv.new_timer():start(0, 10, vim.schedule_wrap(function()
          vim.uv.update_time()
          _G.gap, _G.last = math.max(_G.gap, vim.uv.now() - _G.last), vim.uv.now()
        end))
      end
      ---The size the row of large/ shows on the screen, nil while there is none.
      _G.size = function()
        local lnum = _G.adapter.get_node_line(_G.work .. "/box/large")
        if not lnum then return nil end
        vim.cmd.redraw()
        local at = vim.fn.screenpos(_G.win, lnum, 1)
        local cells = {}
        for col = 1, vim.api.nvim_win_get_width(_G.win) do cells[#cells + 1] = vim.fn.screenstring(at.row, col) end
        return table.concat(cells):match("%d[%d%.]* ?[KMG]i?B")
      end]],
      timeout = 50000,
      note = "box/large/ with 20000 files of 1 KB in 100 folders",
    },
    {
      lua = [[require("filetree").setup({
        adapter = "native",
        native = { watch = false, group_empty_dirs = false, fs = { helper = false } },
        features = {
          file_watcher = { enabled = false },
          auto_reveal = { enabled = false },
          git_status = { enabled = false },
          size_info = { enabled = true },
        },
      })
      _G.started = 0
      local system = vim.system
      vim.system = function(cmd, ...)
        local name = type(cmd) == "table" and tostring(cmd[1]):lower() or ""
        if name:find("powershell", 1, true) or name:find("du$") then _G.started = _G.started + 1 end
        return system(cmd, ...)
      end
      _G.adapter = require("filetree").adapter()
      _G.adapter.toggle_at("left", { dir = _G.work })
      _G.win = _G.adapter.get_winid()
      vim.api.nvim_set_current_win(_G.win)
      vim.api.nvim_win_set_cursor(_G.win, { 1, 0 })]],
      note = "the own tree with the size column, box/ closed",
    },
    { settle = 15000, note = "the first open has work of its own, which is not measured here" },
    {
      lua = [[_G.watch()
      _G.adapter.expand_node({ path = _G.work .. "/box" })
      _G.first = _G.size()]],
      note = "open box/",
    },
    {
      expect = "_G.first == nil and _G.adapter.get_node_line(_G.work .. '/box/large') ~= nil",
      note = "the large folder is there without its size",
    },
    { keys = "j", note = "the cursor moves meanwhile" },
    { expect = "vim.api.nvim_win_get_cursor(_G.win)[1] == 2" },
    { wait = "_G.size() ~= nil", timeout = 40000, note = "the size comes later" },
    {
      expect = [[_G.size():match("^%d+") + 0 >= 19 or error(_G.size(), 0)]],
      note = "about 20 MB (`du` counts blocks of the disk, which may be more)",
    },
    { expect = "_G.started >= 1", note = "added up by a process" },
    {
      measure = "_G.gap",
      name = "longest standstill while the size was added up",
      unit = "ms",
      max = 100,
    },
    { expect = "vim.v.errmsg == ''" },
  },
}
