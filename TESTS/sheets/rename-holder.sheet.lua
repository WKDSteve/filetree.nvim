-- Renaming a folder that something holds (task filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor,
-- "EBUSY-Holder"), on Windows with a real second process: the message says that another program works in the folder
-- (which one, Windows does not tell for a folder), or that it is the working directory of this Neovim; a free
-- folder is renamed without a word more.
-- No `feature`: only Windows refuses such a rename.
return {
  id = "filetree.rename-holder",
  title = "filetree.nvim: a rename that Windows refuses says why",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  engine = "rpc",
  sizes = { { rows = 24, cols = 100 } },
  requires = {
    { lua = [[vim.fn.has("win32") == 1]], reason = "only Windows locks a folder in use" },
  },
  steps = {
    {
      lua = [[vim.opt.shortmess:append("IAF"); vim.o.laststatus = 0; vim.o.swapfile = false; vim.g.have_nerd_font = false; vim.o.cmdheight = 3
      local work = vim.fs.normalize(vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname()))) .. "/hold_" .. vim.uv.hrtime() .. "/proj"
      for _, d in ipairs({ "held", "mine", "free" }) do
        vim.fn.mkdir(work .. "/" .. d, "p")
        vim.fn.writefile({ d }, work .. "/" .. d .. "/a.txt")
      end
      _G.work = work
      _G.notes = {}
      vim.notify = function(msg) _G.notes[#_G.notes + 1] = tostring(msg) end
      _G.said = function(text) return table.concat(_G.notes, "\n"):find(text, 1, true) ~= nil end
      _G.there = function(rel) return vim.uv.fs_stat(work .. "/" .. rel) ~= nil end
      vim.cmd.cd(vim.fn.fnameescape(work))
      require("filetree").setup({
        adapter = "native",
        native = { group_empty_dirs = false },
        features = { git_status = { enabled = false }, smart_rename = { enabled = true } },
      })
      _G.adapter = require("filetree").adapter()
      _G.adapter.toggle_at("left", { dir = work })
      _G.win = _G.adapter.get_winid()
      vim.api.nvim_set_current_win(_G.win)
      _G.on = function(rel) vim.api.nvim_win_set_cursor(_G.win, { assert(_G.adapter.get_node_line(work .. "/" .. rel), rel), 0 }) end
      -- a second editor with the folder as its working directory, as a terminal that did `cd` into it
      _G.holder = vim.system({ vim.v.progpath, "-n", "-i", "NONE", "--headless", "-u", "NONE", "+sleep 60" },
        { cwd = work .. "/held" })]],
      note = "three folders in the own tree, a second process works in held/",
    },
    { wait = [[_G.adapter.get_node_line(_G.work .. "/held") ~= nil]], timeout = 5000 },
    { lua = [[_G.notes = {}; vim.api.nvim_set_current_win(_G.win); _G.on("held")]] },
    { input = "r", note = "rename the folder the other process works in" },
    {
      wait = [[vim.fn.mode() == "i" and vim.api.nvim_get_current_line() == "held"]],
      timeout = 5000,
    },
    { input = "<C-u>new-held<CR>" },
    { wait = [[_G.said("Rename failed")]], timeout = 20000, note = "Windows refuses it" },
    {
      expect = [[_G.said("another program works in this folder") or error(table.concat(_G.notes, " | "), 0)]],
      note = "the message says what to look for (Windows names the holder of a file, never of a folder)",
    },
    {
      expect = [[_G.there("held/a.txt") and not _G.there("new-held")]],
      note = "the folder is as it was",
    },
    { lua = "_G.holder:kill(9); _G.holder:wait(5000)" },

    { lua = [[vim.cmd.cd(vim.fn.fnameescape(_G.work .. "/mine"))]] },
    { lua = [[_G.notes = {}; vim.api.nvim_set_current_win(_G.win); _G.on("mine")]] },
    { input = "r", note = "rename the working directory of this Neovim" },
    {
      wait = [[vim.fn.mode() == "i" and vim.api.nvim_get_current_line() == "mine"]],
      timeout = 5000,
    },
    { input = "<C-u>new-mine<CR>" },
    { wait = [[_G.said("Rename failed")]], timeout = 20000 },
    {
      expect = [[_G.said("it is the working directory of this Neovim") or error(table.concat(_G.notes, " | "), 0)]],
      note = "the message says so",
    },

    { lua = [[vim.cmd.cd(vim.fn.fnameescape(_G.work))]] },
    { lua = [[_G.notes = {}; vim.api.nvim_set_current_win(_G.win); _G.on("free")]] },
    { input = "r", note = "rename a folder nobody holds" },
    {
      wait = [[vim.fn.mode() == "i" and vim.api.nvim_get_current_line() == "free"]],
      timeout = 5000,
    },
    { input = "<C-u>new-free<CR>" },
    {
      wait = [[_G.there("new-free/a.txt") and not _G.there("free")]],
      timeout = 10000,
      note = "it is renamed",
    },
    {
      expect = [[not _G.said("held by") and not _G.said("Rename failed")]],
      note = "without a word about a holder",
    },
  },
}
