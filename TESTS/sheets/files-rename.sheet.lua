-- Feature sheet: rename from the tree, one entry (`r`, `:Filetree smartrename`) and all that are shown (`<leader>rb`,
-- `:Filetree rename`, `:Filetree renamebatch dry-run`).
-- Automated, in a child editor with a UI attached: `<Esc>` in the prompt renames nothing, a new name renames the file
-- and its open buffer; for a name that is taken it asks, and only "Overwrite" replaces. The batch buffer lists the
-- names on the screen; dropped it changes nothing, written it renames what was edited, and two equal names are refused.
-- A language server that answers with an error: it asks, and only "Rename anyway" renames.
return {
  id = "filetree.files-rename",
  title = "filetree.nvim: rename an entry of the tree, or many at once in a buffer",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  feature = "filetree.files-rename",
  engine = "rpc",
  minit = "TESTS/minimal_init_sheet_files.lua",
  sizes = { { rows = 24, cols = 90 } },
  steps = {
    {
      lua = [[B.start({
        files = { "lib/a.txt", "lib/b.txt", "lib/c.txt", "top.txt" },
        open = { "lib" },
        features = { rename_batch = { enabled = true, confirm = true } },
      })]],
      note = "three files in lib/, one beside it; the batch asks before it renames",
    },
    {
      wait = [[B.ready() and B.shows("lib/ a.txt b.txt c.txt top.txt")]],
      note = "the tree is drawn",
    },

    -- one: no, yes
    { lua = [[B.at("lib/a.txt")]] },
    { input = "r", note = "r" },
    { wait = [[B.prompts("Rename to")]], note = "it asks for the name" },
    { input = "x<Esc><Esc>", note = "typed, and left with <Esc>" },
    { wait = [[B.back()]] },
    {
      expect = [[B.disk() == "lib/ lib/a.txt lib/b.txt lib/c.txt top.txt"]],
      note = "nothing was renamed",
    },
    { lua = [[vim.api.nvim_win_call(B.editor, function() vim.cmd.edit("lib/a.txt") end)]] },
    { lua = [[B.at("lib/a.txt")]] },
    { input = "r" },
    { wait = [[B.prompts("Rename to")]] },
    { input = "<End><C-u><C-u>new.txt<CR>", note = "a new name" },
    { wait = [[B.disk() == "lib/ lib/b.txt lib/c.txt lib/new.txt top.txt"]], timeout = 10000 },
    { wait = [[B.shows("new.txt b.txt", "a.txt")]], note = "the tree shows it" },
    { wait = [[B.file() == "lib/new.txt"]], note = "the open buffer goes along" },
    { expect = [[B.cat("lib/new.txt") == "lib/a.txt"]], note = "with its text" },

    -- a taken name: no, yes
    { lua = [[B.at("lib/new.txt")]] },
    { input = "r" },
    { wait = [[B.prompts("Rename to")]] },
    { input = "<End><C-u><C-u>b.txt<CR>", note = "a name that is taken" },
    { wait = [[B.ripe("'b.txt' exists")]], timeout = 10000, note = "it asks" },
    { input = "<CR>", note = "Enter takes what is focused: Cancel" },
    { wait = [[B.back()]] },
    {
      expect = [[B.cat("lib/new.txt") == "lib/a.txt" and B.cat("lib/b.txt") == "lib/b.txt"]],
      note = "both files are as they were",
    },
    { lua = [[B.at("lib/new.txt")]] },
    { input = "r" },
    { wait = [[B.prompts("Rename to")]] },
    { input = "<End><C-u><C-u>b.txt<CR>" },
    { wait = [[B.ripe("'b.txt' exists")]], timeout = 10000 },
    { input = "1", note = "Overwrite" },
    { wait = [[B.disk() == "lib/ lib/b.txt lib/c.txt top.txt"]], timeout = 10000 },
    { expect = [[B.cat("lib/b.txt") == "lib/a.txt"]], note = "the renamed one took its place" },

    -- the command
    { lua = [[B.at("lib/c.txt")]] },
    { input = ":Filetree smartrename<CR>", note = ":Filetree smartrename" },
    { wait = [[B.prompts("Rename to")]] },
    { input = "<End><C-u><C-u>d.txt<CR>" },
    { wait = [[B.disk() == "lib/ lib/b.txt lib/d.txt top.txt"]], timeout = 10000 },
    { wait = [[B.shows("d.txt", "c.txt")]] },

    -- many: dropped, written, refused
    { lua = [[B.at("top.txt")]] },
    { keys = "<leader>rb", note = "<leader>rb" },
    {
      wait = [[B.see("d.txt") and B.see("-- filetree: rename")]],
      note = "a buffer with the names",
    },
    { keys = ":%s/txt/md/<CR>" },
    { keys = ":bd!<CR>", note = "dropped" },
    { wait = [[not B.see("-- filetree: rename")]] },
    { expect = [[B.disk() == "lib/ lib/b.txt lib/d.txt top.txt"]], note = "nothing was renamed" },
    { lua = [[B.at("top.txt")]] },
    { input = ":Filetree rename<CR>", note = ":Filetree rename opens the same" },
    { wait = [[B.see("-- filetree: rename")]] },
    { keys = ":%s/txt/md/<CR>" },
    { input = ":w<CR>", note = "written" },
    { wait = [[B.ripe("Rename 3 item(s)?")]], timeout = 10000, note = "it asks" },
    { input = "n", note = "no" },
    { wait = [[not B.see("Rename 3 item(s)?")]] },
    { expect = [[B.disk() == "lib/ lib/b.txt lib/d.txt top.txt"]], note = "nothing was renamed" },
    { input = ":w<CR>" },
    { wait = [[B.ripe("Rename 3 item(s)?")]], timeout = 10000 },
    { input = "y", note = "yes" },
    { wait = [[B.disk() == "lib/ lib/b.md lib/d.md top.md"]], timeout = 10000 },
    { wait = [[B.shows("b.md d.md top.md", "b.txt d.txt top.txt")]] },
    { lua = [[B.at("top.md")]] },
    { keys = "<leader>rb" },
    { wait = [[B.see("-- filetree: rename")]] },
    { keys = ":%s/d.md/b.md/<CR>" },
    { input = ":w<CR>", note = "two files of one folder with the same name" },
    { wait = [[B.heard("already exists")]], note = "refused" },
    { expect = [[B.cat("lib/b.md") == "lib/a.txt" and B.cat("lib/d.md") == "lib/c.txt"]] },
    { keys = ":bd!<CR>" },

    -- only said
    { lua = [[B.at("top.md")]] },
    { keys = ":Filetree renamebatch dry-run<CR>", note = ":Filetree renamebatch dry-run" },
    { expect = [[B.heard("dry-run: ON")]] },
    { keys = "<leader>rb" },
    { wait = [[B.see("-- filetree: rename")]] },
    { keys = ":%s/top/bottom/<CR>" },
    { input = ":w<CR>" },
    { wait = [[B.heard("bottom.md")]], note = "it says what it would do" },
    { expect = [[B.disk() == "lib/ lib/b.md lib/d.md top.md"]], note = "and does nothing" },

    -- a language server that cannot update the references: no, yes
    {
      lua = [[vim.lsp.start({
        name = "refuser",
        cmd = function()
          local closing = false
          return {
            request = function(method, _, answer)
              if method == "initialize" then
                answer(nil, { capabilities = { workspace = { fileOperations = { willRename = { filters = {} } } } } })
              elseif method == "workspace/willRenameFiles" then
                answer({ code = -32603, message = "no project" })
              else
                answer(nil, nil)
              end
              return true, 1
            end,
            notify = function() return true end,
            is_closing = function() return closing end,
            terminate = function() closing = true end,
          }
        end,
      }, { attach = false })]],
      note = "a language server that answers a rename with an error",
    },
    { wait = [[#vim.lsp.get_clients({ name = "refuser" }) == 1]] },
    { lua = [[B.at("top.md")]] },
    { input = "r" },
    { wait = [[B.prompts("Rename to")]] },
    { input = "<End><C-u><C-u>up.md<CR>" },
    { wait = [[B.ripe("Rename anyway?")]], timeout = 10000, note = "it asks" },
    { input = "<CR>", note = "Enter takes what is focused: Cancel" },
    { wait = [[not B.see("Rename anyway?")]] },
    { expect = [[B.disk() == "lib/ lib/b.md lib/d.md top.md"]], note = "nothing was renamed" },
    { lua = [[B.at("top.md")]] },
    { input = "r" },
    { wait = [[B.prompts("Rename to")]] },
    { input = "<End><C-u><C-u>up.md<CR>" },
    { wait = [[B.ripe("Rename anyway?")]], timeout = 10000 },
    { input = "r", note = "Rename anyway" },
    { wait = [[B.disk() == "lib/ lib/b.md lib/d.md up.md"]], timeout = 10000 },
    { expect = [[vim.v.errmsg == ""]], note = "and nothing raised" },
  },
}
