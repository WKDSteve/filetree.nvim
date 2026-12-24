-- Feature sheet: the name of a file in the own tree and the cursor line behind it. The colours are read
-- as they are drawn: a name group that brings the background of `Normal` along leaves a hole in the cursor
-- line on Neovim 0.11 (0.12 draws the same definition without one).
return {
  id = "filetree.native-name-cursorline",
  title = "filetree.nvim: the cursor line of the own tree goes on behind a file name, and a colour of the user holds",
  feature = "filetree.native-views",
  engine = "rpc",
  sizes = { { rows = 12, cols = 80 } },
  steps = {
    {
      lua = [[vim.opt.shortmess:append("IAF"); vim.o.laststatus = 0; vim.o.ruler = false; vim.o.showmode = false; vim.o.swapfile = false; vim.g.have_nerd_font = false; vim.o.termguicolors = true
      vim.cmd("highlight Normal guifg=#aaaaaa guibg=#101010 | highlight CursorLine guibg=#303030")
      local work = vim.fs.normalize(vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname()))) .. "/name_" .. vim.uv.hrtime() .. "/proj"
      vim.fn.mkdir(work, "p")
      vim.fn.writefile({ "x" }, work .. "/guide.md")
      vim.fn.writefile({ "x" }, work .. "/other.md")
      vim.cmd.cd(vim.fn.fnameescape(work))
      _G.open = function()
        require("filetree").setup({
          adapter = "native",
          native = { watch = false, width = 30 },
          features = {
            file_watcher = { enabled = false },
            auto_reveal = { enabled = false },
            git_status = { enabled = false },
            current_hl = { enabled = false },
          },
        })
        local adapter = require("filetree").adapter()
        adapter.toggle_at("left", { dir = work })
        local win = adapter.get_winid()
        vim.api.nvim_set_current_win(win)
        vim.wo[win].cursorline = true
        vim.api.nvim_win_set_cursor(win, { adapter.get_node_line(work .. "/guide.md"), 0 })
      end
      _G.open()]],
      note = "the own tree on two files, the cursor on the first",
    },
    { settle = 15000 },
    {
      expect = [[(function() local s = ""; for c = 5, 12 do s = s .. vim.fn.screenstring(3, c) .. vim.fn.screenstring(4, c) end return s end)() == "goutihdeer..mmdd"]],
      note = "guide.md in row 3, other.md in row 4",
    },
    {
      hl = { row = 3, col = 5, cols = 8, fg = "#aaaaaa", bg = "#303030" },
      note = "the cursor line goes on behind the name",
    },
    {
      hl = { row = 4, col = 5, cols = 8, fg = "#aaaaaa", bg = "#101010" },
      note = "the other name is drawn as before",
    },
    { lua = [[vim.cmd("highlight FiletreeName guifg=#ff0000"); vim.cmd("doautocmd ColorScheme")]] },
    { settle = 15000 },
    {
      hl = { row = 3, col = 5, cols = 8, fg = "#ff0000", bg = "#303030" },
      note = "a colour of the user holds",
    },
    { hl = { row = 4, col = 5, cols = 8, fg = "#ff0000", bg = "#101010" }, note = "on every name" },
    {
      lua = [[require("filetree.features.ui.window_style").setup({ enabled = true, highlights_isolate = true }, require("filetree").adapter())]],
      note = "highlights_isolate = true",
    },
    { settle = 15000 },
    {
      hl = { row = 3, col = 5, cols = 8, fg = "#aaaaaa", bg = "#303030" },
      note = "takes the colour away, without a hole",
    },
  },
}
