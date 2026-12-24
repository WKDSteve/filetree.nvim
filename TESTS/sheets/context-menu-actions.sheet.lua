-- Feature sheet: entries of the context menu of the own tree, chosen with the keyboard after a right click.
-- Automated, in a child editor with a UI attached, on Linux (a trash of its own): the menu opens on the clicked entry,
-- `<Esc>` does nothing, "Create file / dir", "Rename", "Copy", "Paste" and "Trash" do what their keys do, to the
-- clicked entry, on the disk and in the rows of the tree; "No" to the question of "Trash" deletes nothing.
return {
  id = "filetree.context-menu-actions",
  title = "filetree.nvim: create, rename, copy, paste and trash from the context menu",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  feature = "filetree.context-menu",
  engine = "rpc",
  minit = "TESTS/minimal_init_sheet_files.lua",
  sizes = { { rows = 40, cols = 100 } },
  requires = {
    {
      lua = [[vim.fn.has("linux") == 1 and vim.fn.has("wsl") == 0]],
      reason = "a trash of its own exists on Linux",
    },
  },
  steps = {
    {
      lua = [[B.own_trash()
      B.start({ files = { "dir/inner.txt", "one.txt", "two.txt" }, open = { "dir" } })
      -- a right click on the name of an entry, as the terminal sends it
      function B.click(rel)
        B.at(rel)
        vim.cmd("normal! gg")
        local row = vim.fn.screenpos(B.tree(), B.adapter.get_node_line(B.path(rel)), 1).row
        vim.o.mousetime = 1
        vim.api.nvim_input(("<RightMouse><8,%d><RightRelease><8,%d>"):format(row - 1, row - 1))
      end
      -- the entry with this name, by the keys a person uses: down to its row, Enter
      function B.pick(name)
        for line, text in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
          if text:find(name, 1, true) then
            local steps = 0
            while vim.api.nvim_win_get_cursor(0)[1] ~= line and steps < 60 do
              vim.api.nvim_feedkeys("j", "xm", false)
              steps = steps + 1
            end
            return vim.api.nvim_input("<CR>")
          end
        end
        error("no entry " .. name)
      end]],
      note = "a folder with a file, two files",
    },
    { wait = [[B.ready() and B.shows("dir/ inner.txt one.txt two.txt")]] },
    { lua = [[B.click("one.txt")]], note = "right click" },
    { wait = [[B.asks("Create file / dir")]], note = "the menu" },
    { input = "<Esc>" },
    { wait = [[not B.see("Create file / dir")]] },
    { expect = [[B.disk() == "dir/ dir/inner.txt one.txt two.txt"]], note = "nothing happened" },

    { lua = [[B.click("dir")]] },
    { wait = [[B.asks("Create file / dir")]] },
    { lua = [[B.pick("Create file / dir")]], note = "Create file / dir" },
    { wait = [[B.prompts("Create in dir/")]], note = "in the clicked folder" },
    { input = "new.txt<CR>" },
    { wait = [[B.cat("dir/new.txt") == "" and B.shows("new.txt")]] },

    { lua = [[B.click("one.txt")]] },
    { wait = [[B.asks("Create file / dir")]] },
    { lua = [[B.pick("Rename")]], note = "Rename" },
    { wait = [[B.prompts("Rename to")]] },
    { input = "<End><C-u><C-u>uno.txt<CR>" },
    {
      wait = [[B.cat("uno.txt") == "one.txt" and B.cat("one.txt") == nil and B.shows("uno.txt", "one.txt")]],
      timeout = 10000,
    },

    { lua = [[B.click("uno.txt")]] },
    { wait = [[B.asks("Create file / dir")]] },
    { lua = [[B.pick("Copy")]], note = "Copy" },
    { wait = [[B.heard("1 item(s)")]] },
    { lua = [[B.click("dir")]] },
    { wait = [[B.asks("Create file / dir")]] },
    { lua = [[B.pick("Paste")]], note = "Paste on the folder" },
    {
      wait = [[B.cat("dir/uno.txt") == "one.txt" and B.cat("uno.txt") == "one.txt"]],
      timeout = 10000,
    },

    { lua = [[B.click("two.txt")]] },
    { wait = [[B.asks("Create file / dir")]] },
    { lua = [[B.pick("Trash")]], note = "Trash" },
    { wait = [[B.ripe("[ Yes ]") and B.see("two.txt")]], note = "it asks" },
    { input = "n" },
    { wait = [[not B.see("[ Yes ]")]] },
    {
      expect = [[B.cat("two.txt") == "two.txt" and B.trash() == ""]],
      note = "nothing was deleted",
    },
    { lua = [[B.click("two.txt")]] },
    { wait = [[B.asks("Create file / dir")]] },
    { lua = [[B.pick("Trash")]] },
    { wait = [[B.ripe("[ Yes ]")]] },
    { input = "y" },
    { wait = [[B.trash() == "two.txt" and B.cat("two.txt") == nil]], timeout = 10000 },
    { wait = [[B.shows("uno.txt", "two.txt")]] },
    { expect = [[vim.v.errmsg == ""]], note = "and nothing raised" },
  },
}
