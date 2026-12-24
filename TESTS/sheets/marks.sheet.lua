-- Feature sheet: marks in the tree (`m`, `]m`, `[m`, `<leader>mi`, `<leader>mc`, `<leader>ms`, `gm`, `]M`, `[M`, `m` and
-- `[m` on a selection, `:Filetree marks ...`).
-- Automated, in a child editor with a UI attached: after each key the ticks in the rows of the tree on the screen and
-- the list of the marked entries say the same; the keys that jump put the cursor on a marked row. Nothing on the disk
-- is touched.
return {
  id = "filetree.marks",
  title = "filetree.nvim: mark entries, one, a selection and all, and jump between them",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  feature = "filetree.marks",
  engine = "rpc",
  minit = "TESTS/minimal_init_sheet_files.lua",
  sizes = { { rows = 24, cols = 90 } },
  steps = {
    {
      lua = [[B.start({ files = { "a.txt", "b.txt", "c.txt", "d.txt" } })
      -- the names of the rows with a tick on the screen, and the marked ones, which have to be the same
      function B.ticked()
        local rows, marked = {}, {}
        for _, row in ipairs(vim.split(B.screen(), "\n")) do
          if row:find("✓", 1, true) then rows[#rows + 1] = row:match("(%S+)%s*│") or row:match("(%S+/)") end
        end
        for _, path in ipairs(require("filetree").feature("marks").get_marked()) do
          marked[#marked + 1] = vim.fs.basename(path)
        end
        table.sort(rows) table.sort(marked)
        rows, marked = table.concat(rows, " "), table.concat(marked, " ")
        return rows == marked and rows or ("rows: " .. rows .. " marked: " .. marked)
      end]],
      note = "four files",
    },
    { wait = [[B.ready() and B.shows("a.txt b.txt c.txt d.txt") and B.ticked() == ""]] },
    { lua = [[B.at("b.txt")]] },
    { keys = "m", note = "m marks" },
    { wait = [[B.ticked() == "b.txt"]] },
    { lua = [[B.at("b.txt")]] },
    { keys = "m", note = "m again takes it back" },
    { wait = [[B.ticked() == ""]] },

    -- a selection
    { lua = [[B.at("a.txt")]] },
    { keys = "Vjjm", note = "three selected, m" },
    { wait = [[B.ticked() == "a.txt b.txt c.txt"]] },
    { expect = [[vim.api.nvim_get_mode().mode == "n"]], note = "the selection is over" },
    { lua = [[B.at("b.txt")]] },
    { keys = "Vj[m", note = "two of them selected, [m" },
    { wait = [[B.ticked() == "a.txt"]] },

    -- invert, all, none
    { lua = [[B.at("a.txt") vim.cmd("normal! gg")]] },
    { keys = "<leader>mi", note = "<leader>mi inverts" },
    {
      wait = [[B.ticked():find("b.txt c.txt d.txt", 1, true) ~= nil and not B.ticked():find("a.txt", 1, true)]],
    },
    { keys = "]m", note = "]m marks all" },
    { wait = [[B.ticked():find("a.txt b.txt c.txt d.txt", 1, true) ~= nil]] },
    { keys = "[m", note = "[m takes all back" },
    { wait = [[B.ticked() == ""]] },
    { keys = ":Filetree marks all<CR>", note = ":Filetree marks all" },
    { wait = [[B.ticked():find("a.txt b.txt c.txt d.txt", 1, true) ~= nil]] },
    { keys = ":Filetree marks clear<CR>", note = ":Filetree marks clear" },
    { wait = [[B.ticked() == ""]] },

    -- jump, show, clear
    { lua = [[B.at("b.txt")]] },
    { keys = "m" },
    { lua = [[B.at("d.txt")]] },
    { keys = "m" },
    { wait = [[B.ticked() == "b.txt d.txt"]] },
    { keys = "]M", note = "]M: the next one, round the end" },
    { expect = [[B.node() == "b.txt"]] },
    { keys = "]M" },
    { expect = [[B.node() == "d.txt"]] },
    { keys = "[M", note = "[M: the one before" },
    { expect = [[B.node() == "b.txt"]] },
    { keys = "2gm", note = "2gm: the second" },
    { expect = [[B.node() == "d.txt"]] },
    { keys = "gm", note = "gm: the first" },
    { expect = [[B.node() == "b.txt"]] },
    { keys = "<leader>ms", note = "<leader>ms shows them" },
    { wait = [[B.asks("Marked nodes (2)")]] },
    { keys = "q" },
    { wait = [[B.back()]] },
    { keys = ":Filetree marks show<CR>", note = ":Filetree marks show" },
    { wait = [[B.asks("Marked nodes (2)")]] },
    { keys = "q" },
    { wait = [[B.back()]] },
    { keys = "<leader>mc", note = "<leader>mc forgets them" },
    { wait = [[B.ticked() == ""]] },
    {
      expect = [[B.disk() == "a.txt b.txt c.txt d.txt" and vim.v.errmsg == ""]],
      note = "nothing else happened",
    },
  },
}
