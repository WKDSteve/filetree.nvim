-- Feature sheet: delete and undo (`d`, `U`, `<leader>th`, `:Filetree trash ...`, `:Filetree safety ...`).
-- Automated, in a child editor with a UI attached: the trash is a folder of the sheet (`B.own_trash`), never the one of
-- the machine. `d` asks and names the file; "No", `<Esc>` and Enter delete nothing. After "Yes" the file is
-- gone from the disk and from the rows of the tree and lies in the trash with its text; `U` brings it back. Marked
-- entries go together after one question. `U` where the name is taken again asks, and "No" leaves the new file alone.
return {
  id = "filetree.files-trash",
  title = "filetree.nvim: delete into the trash, one and many, and undo",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  feature = "filetree.trash",
  engine = "rpc",
  minit = "TESTS/minimal_init_sheet_files.lua",
  sizes = { { rows = 24, cols = 90 } },
  steps = {
    {
      lua = [[B.own_trash()
      B.start({
        files = { "old/a.log", "old/b.log", "old/c.log", "old/d.log", "top.txt" },
        open = { "old" },
        features = { safety = { enabled = true }, trash = { enabled = true, use_safety = true } },
      })]],
      note = "four files in old/, a trash of its own, a copy is kept of what is deleted",
    },
    {
      wait = [[B.ready() and B.shows("old/ a.log b.log c.log d.log top.txt")]],
      note = "the tree is drawn",
    },

    -- one: no, no, no, yes
    { lua = [[B.at("old/a.log")]] },
    { input = "d", note = "d" },
    {
      wait = [[B.ripe("a.log") and B.see("[ Yes ]")]],
      timeout = 10000,
      note = "it asks and names the file",
    },
    { input = "n", note = "no" },
    { wait = [[B.back()]] },
    { input = "d" },
    { wait = [[B.ripe("[ Yes ]")]], timeout = 10000 },
    { input = "<Esc>", note = "<Esc>" },
    { wait = [[B.back()]] },
    { input = "d" },
    { wait = [[B.ripe("[ Yes ]")]], timeout = 10000 },
    { input = "<CR>", note = "Enter takes what is focused: No" },
    { wait = [[B.back()]] },
    {
      expect = [[B.disk() == "old/ old/a.log old/b.log old/c.log old/d.log top.txt" and B.trash() == "" and B.shows("a.log")]],
      note = "nothing was deleted",
    },
    { input = "d" },
    { wait = [[B.ripe("[ Yes ]")]], timeout = 10000 },
    { input = "y", note = "yes" },
    {
      wait = [[B.trash() == "a.log" and B.undoes("a.log") and B.disk() == "old/ old/b.log old/c.log old/d.log top.txt"]],
      timeout = 10000,
      note = "gone from the folder, in the trash",
    },
    { wait = [[B.shows("b.log", "a.log")]], note = "the tree does not show it any more" },

    -- undo
    { lua = [[B.focus()]] },
    { keys = "<leader>th", note = "<leader>th" },
    { wait = [[B.asks("a.log")]], note = "the history has it" },
    { keys = "q" },
    { wait = [[B.back()]] },
    { keys = "U", note = "U" },
    {
      wait = [[B.cat("old/a.log") == "old/a.log" and B.trash() == ""]],
      timeout = 10000,
      note = "back, with its text",
    },
    { wait = [[B.shows("a.log")]], note = "and in the tree" },

    -- many: cancel, all, back one by one
    { lua = [[B.at("old/a.log")]] },
    { keys = "m" },
    { lua = [[B.at("old/b.log")]] },
    { keys = "m" },
    { input = "d", note = "d with two marked" },
    { wait = [[B.ripe("2 items to trash")]], timeout = 10000, note = "one question for both" },
    { input = "<Esc>" },
    { wait = [[B.back()]] },
    {
      expect = [[B.disk():find("old/a.log old/b.log", 1, true) ~= nil and B.trash() == ""]],
      note = "nothing was deleted",
    },
    { input = "d" },
    { wait = [[B.ripe("2 items to trash")]], timeout = 10000 },
    { input = "1", note = "Delete all at once" },
    {
      wait = [[B.trash() == "a.log b.log" and (B.undoes("a.log") or B.undoes("b.log")) and B.disk() == "old/ old/c.log old/d.log top.txt"]],
      timeout = 10000,
      note = "both are in the trash, the others are not",
    },
    { wait = [[B.shows("c.log d.log", "a.log b.log")]] },
    { lua = [[B.focus()]] },
    { keys = ":Filetree trash history<CR>", note = ":Filetree trash history" },
    { wait = [[B.asks("a.log") and B.see("b.log")]] },
    { keys = "q" },
    { wait = [[B.back()]] },
    { keys = ":Filetree trash undo<CR>", note = ":Filetree trash undo" },
    { wait = [[#vim.split(B.trash(), " ") == 1 and B.trash() ~= ""]], timeout = 10000 },
    { keys = "U" },
    { wait = [[B.trash() == "" and B.cat("old/a.log") and B.cat("old/b.log")]], timeout = 10000 },
    { wait = [[B.shows("a.log b.log")]] },

    -- one after the other: no to the first, yes to the second
    { lua = [[B.at("old/c.log")]] },
    { keys = "m" },
    { lua = [[B.at("old/d.log")]] },
    { keys = "m" },
    { input = "d" },
    { wait = [[B.ripe("2 items to trash")]], timeout = 10000 },
    { input = "2", note = "Confirm individually" },
    { wait = [[B.ripe("[ Yes ]") and B.see("c.log")]], timeout = 10000 },
    { input = "n" },
    { wait = [[B.ripe("d.log") and B.see("[ Yes ]")]], timeout = 10000 },
    { input = "y" },
    { wait = [[B.trash() == "d.log" and B.undoes("d.log")]], timeout = 10000 },
    {
      expect = [[B.cat("old/c.log") == "old/c.log" and B.cat("old/d.log") == nil]],
      note = "only the one with a yes",
    },
    { keys = ":Filetree marks clear<CR>" },

    -- the place is taken again
    { lua = [[B.put("old/d.log", "new") B.at("old/c.log")]], note = "a new file of the same name" },
    { input = "U" },
    { wait = [[B.ripe("is there again")]], timeout = 10000, note = "it asks" },
    { input = "n", note = "no" },
    { wait = [[B.back()]] },
    {
      expect = [[B.cat("old/d.log") == "new" and B.trash() == "d.log"]],
      note = "both are where they were",
    },
    { input = "U" },
    { wait = [[B.ripe("is there again")]], timeout = 10000 },
    { input = "y", note = "yes" },
    { wait = [[B.cat("old/d.log") == "old/d.log"]], timeout = 10000 },
    {
      wait = [[B.trash():find("replaced", 1, true) ~= nil]],
      timeout = 10000,
      note = "the new one is in the trash now",
    },

    -- only said
    { lua = [[B.at("top.txt")]] },
    { keys = ":Filetree trash dry-run<CR>", note = ":Filetree trash dry-run" },
    { expect = [[B.heard("dry-run: ON")]] },
    { input = "d" },
    { wait = [[B.ripe("[ Yes ]") or B.heard("would trash")]], timeout = 10000 },
    { input = "y" },
    { wait = [[B.heard("would trash")]] },
    { expect = [[B.cat("top.txt") == "top.txt"]], note = "and does nothing" },
    { keys = ":Filetree trash dry-run<CR>" },

    -- the copies made before a delete
    { lua = [[B.said = {}]] },
    { keys = ":Filetree safety list<CR>", note = ":Filetree safety list" },
    {
      expect = [[B.heard("Safety backups") and B.heard("a.log")]],
      note = "a copy of what was deleted",
    },
    { keys = ":Filetree safety dry-run<CR>", note = ":Filetree safety dry-run" },
    { expect = [[B.heard("dry-run: ON")]] },
    { expect = [[vim.v.errmsg == ""]], note = "and nothing raised" },
  },
}
