-- Feature sheet: the tree closes when a file is opened from it (features.close_on_open), and `<C-CR>` keeps it open.
-- Automated, in a child editor with a UI attached: Enter on a file, the tree opened again by its command, `<C-CR>` on
-- another file, and the window of the tree is looked for after each.
return {
  id = "filetree.close-on-open",
  title = "filetree.nvim: Enter closes the tree, <C-CR> keeps it",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  feature = "filetree.close-on-open",
  engine = "rpc",
  minit = "TESTS/minimal_init_sheet_files.lua",
  sizes = { { rows = 20, cols = 80 } },
  steps = {
    {
      lua = [[B.start({
        files = { "one.txt", "two.txt" },
        features = { close_on_open = { enabled = true }, tree_toggle = { enabled = true } },
      })]],
      note = "two files",
    },
    { wait = [[B.ready() and B.shows("one.txt two.txt")]] },
    { lua = [[B.at("one.txt")]] },
    { keys = "<CR>", note = "<CR>" },
    {
      wait = [[B.tree() == nil and vim.api.nvim_buf_get_name(0):find("one.txt", 1, true) ~= nil]],
      note = "the file, and no tree",
    },
    { keys = ":Filetree toggle<CR>", note = "opened again" },
    { wait = [[B.tree() ~= nil and B.shows("one.txt two.txt")]] },
    { lua = [[B.at("two.txt")]] },
    { keys = "<C-CR>", note = "<C-CR>" },
    { wait = [[vim.api.nvim_buf_get_name(0):find("two.txt", 1, true) ~= nil]], note = "the file" },
    { steady = 400 },
    { expect = [[B.tree() ~= nil]], note = "and the tree still beside it" },
    { expect = [[vim.v.errmsg == ""]], note = "nothing raised" },
  },
}
