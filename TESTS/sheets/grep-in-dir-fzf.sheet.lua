-- `gr` with the real fzf-lua and fzf (task filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor): its live grep
-- opens, and what is typed is searched below the folder under the cursor only. <CR> opens the file at the line.
-- fzf-lua is the one of this machine; without it the sheet is skipped. No `feature`: `filetree.grep-in-dir`.
return {
  id = "filetree.grep-in-dir-fzf",
  title = "filetree.nvim: gr opens the live grep of fzf-lua in the folder under the cursor",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  engine = "rpc",
  sizes = { { rows = 24, cols = 120 } },
  requires = {
    {
      lua = [[vim.fn.isdirectory(vim.fs.normalize(vim.env.LOCALAPPDATA and vim.env.LOCALAPPDATA .. "/nvim-data" or vim.env.HOME .. "/.local/share/nvim") .. "/lazy/fzf-lua") == 1]],
      reason = "no fzf-lua in the lazy.nvim directory of this machine",
    },
    { lua = [[vim.fn.executable("rg") == 1]], reason = "no ripgrep" },
    { lua = [[vim.fn.executable("fzf") == 1]], reason = "no fzf" },
  },
  steps = {
    {
      lua = [[vim.opt.shortmess:append("IAF"); vim.o.laststatus = 0; vim.o.swapfile = false; vim.g.have_nerd_font = false; vim.o.cmdheight = 3
      for _, what in ipairs({ "data", "state", "cache" }) do vim.fn.mkdir(vim.fn.stdpath(what), "p") end
      local lazy = vim.fs.normalize(vim.env.LOCALAPPDATA and vim.env.LOCALAPPDATA .. "/nvim-data" or vim.env.HOME .. "/.local/share/nvim") .. "/lazy/"
      for _, name in ipairs({ "fzf-lua" }) do vim.opt.rtp:append(lazy .. name) end
      require("fzf-lua").setup({ winopts = { preview = { hidden = true } } })
      local work = vim.fs.normalize(vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname()))) .. "/grep_" .. vim.uv.hrtime() .. "/proj"
      for rel, lines in pairs({
        ["src/a.lua"] = { "local needle_one = 1", "return needle_one" },
        ["src/sub/b.lua"] = { "-- nothing here", "print('needle_two')" },
        ["other/c.lua"] = { "needle_outside" },
      }) do
        vim.fn.mkdir(vim.fs.dirname(work .. "/" .. rel), "p")
        vim.fn.writefile(lines, work .. "/" .. rel)
      end
      vim.cmd.cd(vim.fn.fnameescape(work))
      _G.work = work
      require("filetree").setup({
        adapter = "native",
        native = { watch = false, group_empty_dirs = false },
        features = {
          file_watcher = { enabled = false },
          auto_reveal = { enabled = false },
          git_status = { enabled = false },
          grep_in_dir = { enabled = true, prefer = "fzf-lua" },
        },
      })
      _G.adapter = require("filetree").adapter()
      _G.adapter.toggle_at("left", { dir = work })
      _G.win = _G.adapter.get_winid()
      vim.api.nvim_set_current_win(_G.win)
      vim.api.nvim_win_set_cursor(_G.win, { _G.adapter.get_node_line(work .. "/src"), 0 })]],
      note = "src/a.lua and src/sub/b.lua hold 'needle', other/c.lua too; the cursor on the folder src",
    },
    {
      lua = [[---What fzf shows, its terminal as text; "" without it.
      _G.fzf = function()
        if vim.bo.buftype ~= "terminal" then return "" end
        return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
      end]],
    },
    { input = "gr", note = "search in src" },
    {
      wait = "vim.bo.filetype == 'fzf' and vim.fn.mode() == 't'",
      timeout = 10000,
      note = "fzf-lua opens",
    },
    { wait = "_G.fzf():find('0/0', 1, true) ~= nil", timeout = 10000, note = "and fzf is ready" },
    { input = "needle" },
    {
      wait = "select(2, _G.fzf():gsub('a%.lua:', '')) == 2 and _G.fzf():find('sub/b.lua:', 1, true) ~= nil",
      timeout = 15000,
      note = "the three lines below src",
    },
    { expect = "_G.fzf():find('c.lua', 1, true) == nil", note = "not the one of other/c.lua" },
    { input = "_two" },
    {
      wait = "_G.fzf():find('a.lua', 1, true) == nil and _G.fzf():find('sub/b.lua:', 1, true) ~= nil",
      timeout = 15000,
      note = "one is left",
    },
    { input = "<CR>" },
    {
      wait = "vim.api.nvim_buf_get_name(0):gsub('\\\\', '/') == _G.work .. '/src/sub/b.lua'",
      timeout = 10000,
      note = "<CR> opens the file",
    },
    {
      expect = "vim.api.nvim_win_get_cursor(0)[1] == 2 and vim.api.nvim_get_current_win() ~= _G.win",
      note = "at its line, beside the tree",
    },
  },
}
