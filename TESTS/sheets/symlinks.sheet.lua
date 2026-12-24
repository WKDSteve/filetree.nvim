-- Feature sheet: symbolic links from the tree (`:Filetree symlink ...`).
-- Automated, in a child editor with a UI attached, not on Windows (a link needs a right there): a typed target becomes a
-- link after the question which kind, `<Esc>` makes none and a taken name is not replaced; `mark` and `paste` do it
-- without a question; `check` and `checkall` say what is broken; `repair` offers a target and relinks, or leaves it;
-- `delete` takes links only. The trash is a folder of the sheet, and no disk is searched.
return {
  id = "filetree.symlinks",
  title = "filetree.nvim: make, check, repair and delete symbolic links from the tree",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  feature = "filetree.symlinks",
  engine = "rpc",
  minit = "TESTS/minimal_init_sheet_files.lua",
  sizes = { { rows = 24, cols = 90 } },
  requires = {
    {
      lua = [[vim.fn.has("linux") == 1 and vim.fn.has("wsl") == 0]],
      reason = "links and a trash of its own: Linux",
    },
  },
  steps = {
    {
      lua = [[B.own_trash()
      package.preload["gopath.resolvers.common.tailsearch"] = function() error("not here") end
      B.start({ files = { "real/one.txt", "real/two.txt", "links/", "repos/moved.txt" }, open = { "links" } })
      vim.env.REPOS_DIR = B.path("repos")
      function B.link(rel) return vim.uv.fs_readlink(B.path(rel)) end]],
      note = "a folder with two files, one for the links",
    },
    { wait = [[B.ready() and B.shows("links/ real/ repos/")]] },

    -- by a typed target
    { lua = [[B.at("links")]] },
    { input = ":Filetree symlink<CR>", note = ":Filetree symlink" },
    { wait = [[B.prompts("Link target")]], note = "it asks for the target" },
    { input = "real/one.txt<Esc><Esc>", note = "left with <Esc>" },
    { wait = [[B.back()]] },
    { expect = [[#vim.fn.readdir(B.path("links")) == 0]], note = "no link" },
    { input = ":Filetree symlink<CR>" },
    { wait = [[B.prompts("Link target")]] },
    { input = "real/one.txt<CR>" },
    { wait = [[B.ripe('Link "one.txt" as:')]], note = "it asks which kind" },
    { input = "<Esc>" },
    { wait = [[B.back()]] },
    { expect = [[#vim.fn.readdir(B.path("links")) == 0]], note = "no link" },
    { input = ":Filetree symlink<CR>" },
    { wait = [[B.prompts("Link target")]] },
    { input = "real/one.txt<CR>" },
    { wait = [[B.ripe('Link "one.txt" as:')]] },
    { input = "1", note = "Symlink" },
    {
      wait = [[B.link("links/one.txt") ~= nil and B.cat("links/one.txt") == "real/one.txt"]],
      timeout = 10000,
    },
    { wait = [[B.shows("one.txt")]], note = "the tree shows it" },
    { lua = [[B.at("links")]] },
    { input = ":Filetree symlink<CR>" },
    { wait = [[B.prompts("Link target")]] },
    { input = "real/one.txt<CR>", note = "the name is taken" },
    { wait = [[B.heard("Already exists")]], note = "refused" },

    -- marked and pasted
    { lua = [[B.adapter.expand_node({ path = B.path("real") })]] },
    { wait = [[B.shows("two.txt")]] },
    { lua = [[B.at("real/two.txt")]] },
    { keys = ":Filetree symlink mark<CR>", note = ":Filetree symlink mark" },
    { lua = [[B.at("links")]] },
    { keys = ":Filetree symlink paste<CR>", note = ":Filetree symlink paste" },
    {
      wait = [[B.link("links/two.txt") ~= nil and B.cat("links/two.txt") == "real/two.txt"]],
      timeout = 10000,
    },

    -- broken ones
    {
      lua = [[vim.uv.fs_symlink("/elsewhere/repos/moved.txt", B.path("links/moved.txt"))
      vim.uv.fs_symlink("/elsewhere/nothing.txt", B.path("links/lost.txt"))]],
      note = "two links to nowhere",
    },
    { keys = "R" },
    { wait = [[B.shows("moved.txt lost.txt")]] },
    { lua = [[B.at("links/one.txt")]] },
    { keys = ":Filetree symlink check<CR>", note = ":Filetree symlink check" },
    { expect = [[B.heard("[ok]")]] },
    { lua = [[B.at("links/lost.txt")]] },
    { keys = ":Filetree symlink check<CR>" },
    { expect = [[B.heard("[broken]")]] },
    { keys = "m" },
    { lua = [[B.at("links/one.txt")]] },
    { keys = "m" },
    { keys = ":Filetree symlink checkall<CR>", note = ":Filetree symlink checkall" },
    { wait = [[B.asks("1 ok, 1 broken")]] },
    { keys = "q" },
    { wait = [[B.back()]] },
    {
      input = ":Filetree symlink repairall<CR>",
      note = ":Filetree symlink repairall, nothing found",
    },
    { wait = [[B.ripe("no candidate found")]] },
    { input = "2", note = "Keep broken" },
    { wait = [[B.back()]] },
    { expect = [[B.link("links/lost.txt") == "/elsewhere/nothing.txt" and B.trash() == ""]] },
    { keys = ":Filetree marks clear<CR>" },
    { lua = [[B.at("links/moved.txt")]] },
    { input = ":Filetree symlink repair<CR>", note = ":Filetree symlink repair" },
    { wait = [[B.ripe("pick a new target")]], note = "the same path below $REPOS_DIR" },
    { input = "<Esc>" },
    { wait = [[B.back()]] },
    { expect = [[B.link("links/moved.txt") == "/elsewhere/repos/moved.txt"]], note = "as it was" },
    { input = ":Filetree symlink repair<CR>" },
    { wait = [[B.ripe("pick a new target")]] },
    { input = "gg<CR>", note = "the first one" },
    {
      wait = [[B.cat("links/moved.txt") == "repos/moved.txt"]],
      timeout = 10000,
      note = "the link leads somewhere",
    },

    -- delete
    { lua = [[B.at("real/two.txt")]] },
    { keys = "m" },
    { lua = [[B.at("links/two.txt")]] },
    { keys = "m" },
    {
      input = ":Filetree symlink delete<CR>",
      note = ":Filetree symlink delete, with a file marked, too",
    },
    { wait = [[B.ripe("[ Yes ]")]], note = "it asks for the link alone" },
    { input = "n" },
    { wait = [[B.back()]] },
    { expect = [[B.link("links/two.txt") ~= nil]], note = "nothing was deleted" },
    { input = ":Filetree symlink delete<CR>" },
    { wait = [[B.ripe("[ Yes ]")]] },
    { input = "y" },
    { wait = [[B.link("links/two.txt") == nil and B.trash() == "two.txt"]], timeout = 10000 },
    {
      expect = [[B.cat("real/two.txt") == "real/two.txt"]],
      note = "the file it led to is still there",
    },
    { expect = [[vim.v.errmsg == ""]], note = "and nothing raised" },
  },
}
