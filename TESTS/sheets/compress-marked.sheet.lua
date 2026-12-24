-- Feature sheet: compress several marked entries (`gz`, `:Filetree compress`, `... each`, `... together`).
-- Automated, in a child editor with a UI attached: with marks `gz` asks, "Cancel" writes nothing; "each" writes one zip
-- per entry, "together" asks for one name, `<Esc>` there writes nothing. The archiver is the one of the machine.
return {
  id = "filetree.compress-marked",
  title = "filetree.nvim: compress several marked entries, one zip each or one for all",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  feature = "filetree.compress",
  engine = "rpc",
  minit = "TESTS/minimal_init_sheet_files.lua",
  sizes = { { rows = 24, cols = 90 } },
  requires = {
    {
      lua = [[require("filetree.features.system.compress.archiver").detect() ~= nil]],
      reason = "neither zip nor a bsdtar",
    },
  },
  steps = {
    { lua = [[B.start({ files = { "a.txt", "b.txt", "c.txt" } })]], note = "three files" },
    { wait = [[B.ready() and B.shows("a.txt b.txt c.txt")]] },
    { lua = [[B.at("a.txt")]] },
    { keys = "m" },
    { lua = [[B.at("b.txt")]] },
    { keys = "m" },
    { input = "gz", note = "gz with two marked" },
    { wait = [[B.ripe("Compress 2 nodes")]], timeout = 10000, note = "it asks how" },
    { input = "3", note = "Cancel" },
    { wait = [[B.back()]] },
    { expect = [[B.disk() == "a.txt b.txt c.txt"]], note = "nothing was written" },
    { input = ":Filetree compress<CR>", note = ":Filetree compress asks the same" },
    { wait = [[B.ripe("Compress 2 nodes")]], timeout = 10000 },
    { input = "<Esc>" },
    { wait = [[B.back()]] },
    { keys = ":Filetree compress each<CR>", note = ":Filetree compress each" },
    {
      wait = [[B.disk() == "a.txt a.txt.zip b.txt b.txt.zip c.txt"]],
      timeout = 10000,
      note = "one each",
    },
    { wait = [[B.shows("a.txt.zip b.txt.zip")]] },
    { input = ":Filetree compress together<CR>", note = ":Filetree compress together" },
    { wait = [[B.prompts("Zip 2 node(s) as")]], note = "it asks for the name" },
    { input = "<Esc><Esc>" },
    { wait = [[B.back()]] },
    {
      expect = [[B.disk() == "a.txt a.txt.zip b.txt b.txt.zip c.txt"]],
      note = "nothing was written",
    },
    { input = ":Filetree compress together<CR>" },
    { wait = [[B.prompts("Zip 2 node(s) as")]] },
    { input = "<End><C-u><C-u>all<CR>" },
    { wait = [[#(B.cat("all.zip") or "") > 0]], timeout = 10000, note = "one for both" },
    {
      expect = [[B.cat("all.zip"):find("a.txt", 1, true) ~= nil and B.cat("all.zip"):find("b.txt", 1, true) ~= nil and not B.cat("all.zip"):find("c.txt", 1, true)]],
      note = "with the two marked files in it",
    },
    { expect = [[vim.v.errmsg == ""]], note = "and nothing raised" },
  },
}
