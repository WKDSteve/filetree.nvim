-- The float preview of the own tree with real keys (UX live checklist 2026-09-29, F-2 and T1-6; task
-- ALL/blaetter-fuer-die-ux-live-checkliste-8-bloecke):
-- * F-2: `<Tab>` on a file opens the preview float; `j`/`k` then move in the tree (the cursor stays there) and the
--   preview follows to the file under the cursor
-- * T1-6: after `:UI kit-preset hacker` the preview has the preset's ASCII border, a Kit highlight and its green
-- gaps.lua checks the same float through `preview.toggle()` (no focus theft, a Kit group); this sheet types the keys.
return {
  id = "filetree.preview-float-focus",
  title = "filetree.nvim: <Tab> float preview, j/k keep the cursor in the tree, the preview follows and is themed",
  task = "ALL/blaetter-fuer-die-ux-live-checkliste-8-bloecke",
  engine = "rpc",
  sizes = { { rows = 24, cols = 100 } },
  steps = {
    {
      lua = [[vim.opt.shortmess:append("IAF"); vim.o.swapfile = false; vim.g.have_nerd_font = false
      local work = vim.fs.normalize(vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname()))) .. "/pff_" .. vim.uv.hrtime()
      vim.fn.mkdir(work, "p")
      vim.fn.writefile({ "return 'alpha'" }, work .. "/a.lua")
      vim.fn.writefile({ "return 'bravo'" }, work .. "/b.lua")
      vim.fn.writefile({ "return 'charlie'" }, work .. "/c.lua")
      vim.cmd.cd(vim.fn.fnameescape(work))
      _G.work = work
      require("ui.bindings.usrcmds").setup()
      require("filetree").setup({
        adapter = "native",
        native = { watch = false, width = 30 },
        features = {
          file_watcher = { enabled = false },
          auto_reveal = { enabled = false },
          git_status = { enabled = false },
          preview = { enabled = true, mode = "float", cursor_debounce_ms = 20 },
        },
      })
      local adapter = require("filetree").adapter()
      adapter.toggle_at("left", { dir = work })
      _G.tree_win = adapter.get_winid()
      vim.api.nvim_set_current_win(_G.tree_win)
      vim.api.nvim_win_set_cursor(_G.tree_win, { adapter.get_node_line(work .. "/a.lua"), 0 })
      _G.float = function()
        for _, w in ipairs(vim.api.nvim_list_wins()) do
          if vim.api.nvim_win_get_config(w).relative ~= "" then return w end
        end
      end
      _G.shows = function(word)
        local w = _G.float()
        if not w then return false end
        local l = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false)
        return table.concat(l, "\n"):find(word, 1, true) ~= nil
      end]],
      note = "three Lua files, the own tree on the left with the float preview on, the cursor on a.lua",
    },
    {
      expect = "vim.api.nvim_get_current_line():find('a.lua', 1, true)",
      note = "the cursor is on a.lua",
    },

    -- F-2
    { keys = "<Tab>", note = "<Tab> on a.lua" },
    { wait = "_G.shows('alpha')", timeout = 3000, note = "F-2: the float preview shows a.lua" },
    {
      expect = "vim.api.nvim_get_current_win() == _G.tree_win",
      note = "F-2: the cursor stayed in the tree",
    },
    { keys = "j", note = "j" },
    {
      wait = "_G.shows('bravo')",
      timeout = 3000,
      note = "F-2: the preview follows to b.lua",
    },
    {
      expect = "vim.api.nvim_get_current_win() == _G.tree_win"
        .. " and vim.api.nvim_get_current_line():find('b.lua', 1, true)",
      note = "F-2: j moved in the tree, not in the preview",
    },
    { keys = "j" },
    { wait = "_G.shows('charlie')", timeout = 3000, note = "F-2: a second j, c.lua" },
    { keys = "k" },
    { wait = "_G.shows('bravo')", timeout = 3000, note = "F-2: k goes back to b.lua" },
    {
      expect = "vim.api.nvim_get_current_win() == _G.tree_win"
        .. " and vim.api.nvim_get_current_line():find('b.lua', 1, true)",
      note = "F-2: and the cursor is still in the tree",
    },

    -- T1-6
    { keys = "<Tab>", note = "close the preview" },
    { wait = "_G.float() == nil", timeout = 3000 },
    { keys = ":UI kit-preset hacker<CR>" },
    { keys = "<Tab>", note = "open it again under the preset" },
    { wait = "_G.shows('bravo')", timeout = 3000 },
    {
      expect = "(function() local b = vim.api.nvim_win_get_config(_G.float()).border"
        .. " local first = type(b) == 'table' and b[1] if type(first) == 'table' then first = first[1] end"
        .. " return first == '+' end)()",
      note = "T1-6: the preview has the ASCII border of hacker",
    },
    {
      expect = "vim.api.nvim_get_option_value('winhighlight', { win = _G.float() }):find('Kit', 1, true)",
      note = "T1-6: and a Kit highlight",
    },
    {
      hl = { text = "return 'bravo'", bg = "#060a06" },
      note = "T1-6: on the preset's black (the text keeps its Lua syntax colours)",
    },
  },
}
