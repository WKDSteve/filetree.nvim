-- Feature sheet: the references to a file (rename and delete with links in other files, `:Filetree refs ...`,
-- `:Filetree references`, `:Filetree mdrefs ...`).
-- Automated, in a child editor with a UI attached, on Linux (a trash of its own): after a rename the question about the
-- links comes, "no" leaves the other files as they are, "yes" writes the new name into them and `refs undo` takes it
-- back. `references` lists the places and Enter goes there. `unused` lists the picture nobody shows; cancelled it
-- stays, confirmed only it goes to the trash.
return {
  id = "filetree.refs",
  title = "filetree.nvim: links to a file, on rename, on request, and the files nobody links to",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  feature = "filetree.refs",
  engine = "rpc",
  minit = "TESTS/minimal_init_sheet_files.lua",
  sizes = { { rows = 24, cols = 90 } },
  requires = {
    {
      lua = [[vim.fn.has("linux") == 1 and vim.fn.has("wsl") == 0]],
      reason = "a trash of its own exists on Linux",
    },
  },
  steps = {
    {
      lua = [[B.own_trash()
      B.start({
        files = { ".git/", "guide.md", "index.md", "img/used.png", "img/alone.png" },
        text = { ["index.md"] = "# Index\n\nSee [the guide](guide.md).\n\n![x](img/used.png)\n" },
        open = { "img" },
        setup = { refs = { picker = "quickfix" } },
      })]],
      note = "index.md links to guide.md and shows img/used.png",
    },
    { wait = [[B.ready() and B.shows("guide.md index.md used.png alone.png")]] },

    -- asked for
    { lua = [[B.at("guide.md")]] },
    { keys = ":Filetree references<CR>", note = ":Filetree references" },
    { wait = [[B.asks("index.md:3")]], timeout = 10000, note = "the place, with its line" },
    { keys = "q" },
    { wait = [[B.back()]] },
    { keys = ":Filetree refs list<CR>", note = ":Filetree refs list" },
    { wait = [[B.asks("index.md:3")]], timeout = 10000 },
    { input = "<CR>", note = "Enter goes there" },
    { wait = [[B.file() == "index.md" and vim.api.nvim_win_get_cursor(B.editor)[1] == 3]] },
    { lua = [[B.focus()]] },
    { keys = ":Filetree refs status<CR>", note = ":Filetree refs status" },
    { expect = [[B.heard("markdown")]] },

    -- on rename: no, yes, undone
    { lua = [[B.at("guide.md")]] },
    { input = "r" },
    { wait = [[B.prompts("Rename to")]] },
    { input = "<End><C-u><C-u>manual.md<CR>", note = "guide.md is renamed" },
    { wait = [[B.ripe("reference")]], timeout = 10000, note = "it asks about the link" },
    { input = "<Esc>", note = "<Esc>" },
    { wait = [[B.back()]] },
    {
      expect = [[B.cat("index.md"):find("(guide.md)", 1, true) ~= nil]],
      note = "index.md is as it was",
    },
    {
      lua = [[vim.uv.fs_rename(B.path(B.cat("manual.md") and "manual.md" or "guide.md"), B.path("guide.md")) vim.cmd.checktime() B.focus()]],
    },
    { keys = "R" },
    { wait = [[B.shows("guide.md", "manual.md")]] },
    { lua = [[B.at("guide.md")]] },
    { input = "r" },
    { wait = [[B.prompts("Rename to")]] },
    { input = "<End><C-u><C-u>manual.md<CR>" },
    { wait = [[B.ripe("reference")]], timeout = 10000 },
    { input = "1", note = "update them" },
    {
      wait = [[B.cat("manual.md") and B.cat("index.md"):find("(manual.md)", 1, true) ~= nil]],
      timeout = 10000,
      note = "the link has the new name",
    },
    { lua = [[B.focus()]] },
    { keys = ":Filetree refs undo<CR>", note = ":Filetree refs undo" },
    {
      wait = [[B.cat("index.md"):find("(guide.md)", 1, true) ~= nil]],
      timeout = 10000,
      note = "the old name is back in it",
    },

    -- nobody links to them
    { lua = [[B.at("img")]] },
    { keys = ":Filetree refs unused<CR>", note = ":Filetree refs unused" },
    { wait = [[vim.bo.buftype == "quickfix" and B.see("alone.png")]], timeout = 10000 },
    { expect = [[#vim.fn.getqflist() == 1]], note = "the used one is not in it" },
    { keys = ":Filetree mdrefs cancel<CR>", note = ":Filetree mdrefs cancel" },
    { wait = [[vim.bo.buftype ~= "quickfix"]] },
    {
      expect = [[B.cat("img/alone.png") ~= nil and B.trash() == ""]],
      note = "nothing was deleted",
    },
    { lua = [[B.at("img")]] },
    { keys = ":Filetree refs unused<CR>" },
    { wait = [[vim.bo.buftype == "quickfix" and B.see("alone.png")]], timeout = 10000 },
    { input = ":Filetree mdrefs confirm<CR>", note = ":Filetree mdrefs confirm" },
    { wait = [[B.trash() ~= "" or B.ripe("[ Yes ]")]], timeout = 10000 },
    { lua = [[if B.trash() == "" then vim.api.nvim_input("y") end]] },
    { wait = [[B.trash() == "alone.png" and B.cat("img/alone.png") == nil]], timeout = 10000 },
    {
      expect = [[B.cat("img/used.png") ~= nil and vim.v.errmsg == ""]],
      note = "the used one stays",
    },
  },
}
