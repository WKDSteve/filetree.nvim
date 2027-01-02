-- `gr` with the real telescope.nvim (task filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor): its live grep
-- opens, and what is typed is searched below the folder under the cursor only. <CR> opens the file at the line.
-- telescope.nvim is the one of this machine; without it the sheet is skipped. No `feature`: `filetree.grep-in-dir`.
return {
  id = "filetree.grep-in-dir-telescope",
  title = "filetree.nvim: gr opens the live grep of telescope in the folder under the cursor",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  engine = "rpc",
  sizes = { { rows = 24, cols = 120 } },
  requires = {
    {
      lua = [[vim.fn.isdirectory(vim.fs.normalize(vim.env.LOCALAPPDATA and vim.env.LOCALAPPDATA .. "/nvim-data" or vim.env.HOME .. "/.local/share/nvim") .. "/lazy/plenary.nvim") == 1]],
      reason = "no plenary.nvim in the lazy.nvim directory of this machine",
    },
    {
      lua = [[vim.fn.isdirectory(vim.fs.normalize(vim.env.LOCALAPPDATA and vim.env.LOCALAPPDATA .. "/nvim-data" or vim.env.HOME .. "/.local/share/nvim") .. "/lazy/telescope.nvim") == 1]],
      reason = "no telescope.nvim in the lazy.nvim directory of this machine",
    },
    { lua = [[vim.fn.executable("rg") == 1]], reason = "no ripgrep" },
  },
  steps = {
    {
      lua = [[vim.opt.shortmess:append("IAF"); vim.o.laststatus = 0; vim.o.swapfile = false; vim.g.have_nerd_font = false; vim.o.cmdheight = 3
      for _, what in ipairs({ "data", "state", "cache" }) do vim.fn.mkdir(vim.fn.stdpath(what), "p") end
      local lazy = vim.fs.normalize(vim.env.LOCALAPPDATA and vim.env.LOCALAPPDATA .. "/nvim-data" or vim.env.HOME .. "/.local/share/nvim") .. "/lazy/"
      for _, name in ipairs({ "plenary.nvim", "telescope.nvim" }) do vim.opt.rtp:append(lazy .. name) end
      require("telescope").setup({})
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
          grep_in_dir = { enabled = true, prefer = "telescope" },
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
      lua = [[---The matches on the screen of telescope as "<file>:<line>", sorted; "" without its prompt.
      _G.hits = function()
        if vim.bo.filetype ~= "TelescopePrompt" then return "" end
        local out = {}
        local picker = require("telescope.actions.state").get_current_picker(vim.api.nvim_get_current_buf())
        if not picker or not picker.manager then return "" end -- between two searches
        for entry in picker.manager:iter() do
          out[#out + 1] = (entry.filename:gsub("\\", "/"):gsub("^%./", "")) .. ":" .. entry.lnum
        end
        table.sort(out)
        return table.concat(out, " ")
      end]],
    },
    { input = "gr", note = "search in src" },
    {
      wait = "vim.bo.filetype == 'TelescopePrompt' and vim.fn.mode() == 'i'",
      timeout = 10000,
      note = "telescope asks for the pattern",
    },
    { input = "needle" },
    {
      wait = "_G.hits() == 'a.lua:1 a.lua:2 sub/b.lua:2'",
      timeout = 15000,
      note = "the three lines below src, not the one of other/c.lua",
    },
    { input = "_two" },
    { wait = "_G.hits() == 'sub/b.lua:2'", timeout = 15000, note = "one is left" },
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
