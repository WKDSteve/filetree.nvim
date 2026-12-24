-- Feature sheet: a new file or folder from the tree (`a`, `A`, `:Filetree create`, `:Filetree template`).
-- Automated, in a child editor with a UI attached: `a` on a folder asks for a name; `<Esc>` creates nothing; a name
-- makes the file, one with a "/" at the end a folder, one with folders in it those, too. A name that is taken leaves
-- the file that has it as it is. `A` asks for a template and then for the name. After each step the disk and the rows
-- of the tree on the screen are looked at.
return {
  id = "filetree.files-create",
  title = "filetree.nvim: create files and folders from the tree, by name and from a template",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  feature = "filetree.files-create",
  engine = "rpc",
  minit = "TESTS/minimal_init_sheet_files.lua",
  sizes = { { rows = 24, cols = 90 } },
  steps = {
    {
      lua = [[local templates = vim.fs.normalize(vim.fn.tempname()) .. "_templates"
      vim.fn.mkdir(templates, "p")
      vim.fn.writefile({ "from the template" }, templates .. "/note.md")
      B.start({
        files = { "lib/old.lua", "top.txt" },
        open = { "lib" },
        features = { create_from_template = { enabled = true, prefer = "builtin", template_dir = templates } },
      })]],
      note = "a project with lib/old.lua and top.txt, a folder with one template",
    },
    { wait = [[B.ready() and B.shows("lib/ old.lua top.txt")]], note = "the tree is drawn" },

    -- no
    { lua = [[B.at("lib")]] },
    { input = "a", note = "a on the folder" },
    { wait = [[B.prompts("Create in lib/")]], note = "it asks for a name and names the folder" },
    { input = "never.lua<Esc><Esc>", note = "typed, and left with <Esc>" },
    { wait = [[B.back()]], note = "back in the tree" },
    {
      expect = [[B.disk() == "lib/ lib/old.lua top.txt" and B.shows("old.lua", "never.lua")]],
      note = "nothing was created",
    },

    -- a file
    { lua = [[B.at("lib")]] },
    { input = "a" },
    { wait = [[B.prompts("Create in lib/")]] },
    { input = "new.lua<CR>", note = "a name" },
    {
      wait = [[B.disk() == "lib/ lib/new.lua lib/old.lua top.txt"]],
      note = "the file is there, in the folder",
    },
    { wait = [[B.shows("new.lua old.lua")]], note = "the tree shows it" },

    -- a folder, and folders on the way
    { lua = [[B.at("top.txt")]] },
    { input = "a", note = "a on a file: next to it" },
    { wait = [[B.prompts("Create in")]] },
    { input = "empty/<CR>", note = "a / at the end" },
    { wait = [[vim.fn.isdirectory(B.path("empty")) == 1]], note = "a folder" },
    { wait = [[B.shows("empty/")]] },
    { lua = [[B.at("empty")]] },
    { input = "a" },
    { wait = [[B.prompts("Create in empty/")]] },
    { input = "x/y/deep.txt<CR>", note = "folders that are not there yet" },
    { wait = [[B.cat("empty/x/y/deep.txt") == ""]], note = "made on the way" },

    -- taken
    { lua = [[B.at("lib")]] },
    { input = "a" },
    { wait = [[B.prompts("Create in lib/")]] },
    { input = "old.lua<CR>", note = "a name that is taken" },
    { wait = [[B.heard("exists")]], note = "it says so" },
    { expect = [[B.cat("lib/old.lua") == "lib/old.lua"]], note = "the file is as it was" },

    -- the command
    { lua = [[B.at("lib")]] },
    { input = ":Filetree create<CR>", note = ":Filetree create" },
    { wait = [[B.prompts("Create in lib/")]], note = "asks the same" },
    { input = "by_command.lua<CR>" },
    { wait = [[B.cat("lib/by_command.lua") == "" and B.shows("by_command.lua")]] },

    -- a template
    { lua = [[B.at("lib")]] },
    { input = "A", note = "A" },
    { wait = [[B.asks("note.md")]], note = "the templates" },
    { input = "<Esc>", note = "none of them" },
    { wait = [[B.back()]] },
    { expect = [[B.cat("lib/note.md") == nil]], note = "nothing was created" },
    { lua = [[B.at("lib")]] },
    { input = "A" },
    { wait = [[B.asks("note.md")]] },
    { input = "<CR>", note = "this one" },
    { wait = [[B.prompts("New file from")]], note = "it asks for the name" },
    { input = "<End><C-u><C-u>made.md<CR>" },
    {
      wait = [[(B.cat("lib/made.md") or ""):find("from the template", 1, true) ~= nil]],
      note = "the file has the text of the template",
    },
    { wait = [[B.shows("made.md")]] },
    { lua = [[B.at("lib")]] },
    { input = ":Filetree template<CR>", note = ":Filetree template" },
    { wait = [[B.asks("note.md")]] },
    { input = "<CR>" },
    { wait = [[B.prompts("New file from")]] },
    { input = "<End><C-u><C-u>second.md<CR>" },
    { wait = [[(B.cat("lib/second.md") or ""):find("from the template", 1, true) ~= nil]] },
    { expect = [[vim.v.errmsg == ""]], note = "and nothing raised" },
  },
}
