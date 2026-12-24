-- Feature sheet: the ways to open a file from the tree, the preview, and the comparison of two files.
-- Automated, in a child editor with a UI attached: after each key or command the file is in the window, split, tab or
-- list it names, and the text is on the screen. `D` on two files shows them side by side, `:Filetree diff close` ends it.
return {
  id = "filetree.open-variants",
  title = "filetree.nvim: open a file here, beside, below, in a tab, in the list, and compare two",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  feature = "filetree.open-variants",
  engine = "rpc",
  minit = "TESTS/minimal_init_sheet_files.lua",
  sizes = { { rows = 30, cols = 140 } },
  steps = {
    {
      lua = [[B.start({ files = { "a.txt", "b.txt", "c.txt" }, text = { ["a.txt"] = "text of a\n", ["b.txt"] = "text of b\n", ["c.txt"] = "text of c\n" } })
      -- the files in the windows of this tab, sorted
      function B.wins()
        local out = {}
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          local name = vim.fs.basename(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win)))
          if win ~= B.tree() and vim.api.nvim_win_get_config(win).relative == "" then out[#out + 1] = name end
        end
        table.sort(out)
        return table.concat(out, " ")
      end
      function B.listed(rel) return vim.fn.buflisted(B.path(rel)) == 1 end
      -- one editor window with a.txt, the cursor of the tree on `rel`
      function B.reset(rel)
        vim.cmd("silent! tabonly")
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          if win ~= B.tree() and win ~= B.editor and vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
        end
        for _, name in ipairs({ "b.txt", "c.txt" }) do
          local buf = vim.fn.bufnr(B.path(name))
          if buf > 0 then
            vim.api.nvim_win_call(B.editor, function() vim.cmd("silent edit a.txt") end)
            vim.api.nvim_buf_delete(buf, { force = true })
          end
        end
        vim.api.nvim_win_call(B.editor, function() vim.cmd("silent edit a.txt") end)
        B.at(rel)
      end]],
      note = "three files",
    },
    { wait = [[B.ready() and B.shows("a.txt b.txt c.txt")]] },
    { lua = [[B.reset("b.txt")]] },
    { keys = "<CR>", note = "Enter" },
    { wait = [[B.wins() == "b.txt" and B.see("text of b")]] },
    { expect = [[vim.api.nvim_get_current_win() ~= B.tree()]], note = "the cursor is in the file" },
    { lua = [[B.reset("b.txt")]] },
    { keys = "l", note = "l" },
    { wait = [[B.wins() == "b.txt"]] },
    { lua = [[B.reset("b.txt")]] },
    { keys = "o", note = "o" },
    { wait = [[B.wins() == "b.txt"]] },
    { lua = [[B.reset("b.txt")]] },
    { keys = "sg", note = "sg: beside" },
    { wait = [[B.wins() == "a.txt b.txt" and B.see("text of a") and B.see("text of b")]] },
    { expect = [[vim.fn.winlayout()[1] == "row"]] },
    { lua = [[B.reset("b.txt")]] },
    { keys = ":Filetree openas vsplit<CR>", note = ":Filetree openas vsplit" },
    { wait = [[B.wins() == "a.txt b.txt"]] },
    { lua = [[B.reset("b.txt")]] },
    { keys = "sv", note = "sv: above or below" },
    { wait = [[B.wins() == "a.txt b.txt" and B.see("text of a") and B.see("text of b")]] },
    { lua = [[B.reset("b.txt")]] },
    { keys = ":Filetree openas split<CR>", note = ":Filetree openas split" },
    { wait = [[B.wins() == "a.txt b.txt"]] },
    { lua = [[B.reset("b.txt")]] },
    { keys = "st", note = "st: a tab" },
    { wait = [[vim.fn.tabpagenr("$") == 2 and B.see("text of b")]] },
    { lua = [[vim.cmd("tabclose") B.reset("b.txt")]] },
    { keys = ":Filetree openas tabnew<CR>", note = ":Filetree openas tabnew" },
    { wait = [[vim.fn.tabpagenr("$") == 2 and B.see("text of b")]] },
    { lua = [[vim.cmd("tabclose") B.reset("b.txt")]] },
    { keys = "gb", note = "gb: only in the list" },
    { wait = [[B.listed("b.txt")]] },
    { expect = [[B.wins() == "a.txt" and B.back()]] },
    { lua = [[B.reset("b.txt")]] },
    { keys = ":Filetree openas badd<CR>", note = ":Filetree openas badd" },
    { wait = [[B.listed("b.txt")]] },
    { expect = [[B.wins() == "a.txt"]] },
    { lua = [[B.reset("b.txt")]] },
    { keys = "<S-CR>", note = "<S-CR>: only in the list" },
    { wait = [[B.listed("b.txt")]] },
    { expect = [[B.wins() == "a.txt"]] },
    { lua = [[B.reset("b.txt")]] },
    { keys = "sw", note = "sw: one other window, nothing to pick" },
    { wait = [[B.wins() == "b.txt"]] },

    -- the buffers of the window beside
    {
      lua = [[B.reset("a.txt") vim.api.nvim_win_call(B.editor, function() vim.cmd("silent edit b.txt") vim.cmd("silent edit a.txt") end)]],
    },
    { keys = "<C-n>", note = "<C-n>" },
    { wait = [[B.wins() == "b.txt" and B.back()]] },
    { keys = "<C-p>", note = "<C-p>" },
    { wait = [[B.wins() == "a.txt" and B.back()]] },
    { keys = "B", note = "B: on the file before" },
    { wait = [[B.node() == "b.txt"]] },

    -- preview
    { lua = [[B.reset("c.txt")]] },
    { keys = "<Tab>", note = "<Tab>" },
    { wait = [[B.see("text of c")]], note = "shown" },
    { keys = "<S-Tab>", note = "<S-Tab>: into it" },
    { wait = [[vim.api.nvim_get_current_win() ~= B.tree()]] },
    { lua = [[B.at("c.txt")]] },
    { keys = "<Tab>", note = "<Tab> again" },
    { wait = [[not B.see("text of c") and B.see("text of a")]], note = "as before" },

    -- two files
    { lua = [[B.reset("a.txt")]] },
    { keys = "D", note = "D on the first" },
    { expect = [[B.heard("Staged for diff: a.txt")]] },
    { lua = [[B.at("b.txt")]] },
    { keys = "D", note = "D on the second" },
    { wait = [[B.see("text of a") and B.see("text of b")]], note = "side by side" },
    { keys = ":Filetree diff close<CR>", note = ":Filetree diff close" },
    {
      wait = [[#vim.tbl_filter(function(w) return vim.wo[w].diff end, vim.api.nvim_list_wins()) == 0]],
    },
    { lua = [[B.reset("a.txt")]] },
    { keys = "m" },
    { lua = [[B.at("c.txt")]] },
    { keys = "m" },
    { keys = ":Filetree diff marked<CR>", note = ":Filetree diff marked" },
    { wait = [[B.see("text of a") and B.see("text of c")]] },
    { keys = ":Filetree diff close<CR>" },

    -- in place of the open file: with the old one closed, and with it kept
    { lua = [[B.reset("b.txt")]] },
    { keys = "<C-M-CR>", note = "<C-M-CR>: in place of a.txt" },
    { wait = [[B.wins() == "b.txt" and B.see("text of b")]] },
    { wait = [[not B.listed("a.txt")]], note = "which is closed" },
    { lua = [[B.reset("c.txt")]] },
    { keys = "O", note = "O: in place of a.txt" },
    {
      wait = [[B.see("text of c") and not B.see("text of a") and B.tree() == nil]],
      note = "and the tree is closed",
    },
    { expect = [[B.listed("a.txt")]], note = "a.txt is still in the list" },
    { expect = [[vim.v.errmsg == ""]], note = "and nothing raised" },
  },
}
