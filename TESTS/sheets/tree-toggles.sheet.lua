-- Feature sheet: the switches of the own tree -- open and closed, side and float, width, order, root and cwd mode.
-- Automated, in a child editor with a UI attached: after each key or command the window, its rows on the screen or its
-- width are what the switch says, and the second press takes it back where it does.
return {
  id = "filetree.tree-toggles",
  title = "filetree.nvim: open, close, fold, size, sort and root of the tree by key and command",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  feature = "filetree.tree-toggles",
  engine = "rpc",
  minit = "TESTS/minimal_init_sheet_files.lua",
  sizes = { { rows = 30, cols = 120 } },
  steps = {
    {
      lua = [[B.start({
        files = { "docs/a.md", "docs/sub/b.md", "lua/c.lua", "main.md", "zz.txt" },
        text = { ["zz.txt"] = ("z"):rep(9000) },
        open = { "docs" },
        features = { tree_toggle = { enabled = true }, auto_resize = { enabled = true } },
      })
      function B.width() return vim.api.nvim_win_get_width(B.tree()) end
      function B.side()
        if not B.tree() then return "closed" end
        if vim.api.nvim_win_get_config(B.tree()).relative ~= "" then return "float" end
        if #vim.api.nvim_tabpage_list_wins(0) == 1 then return "here" end
        return vim.api.nvim_win_get_position(B.tree())[2] == 0 and "left" or "right"
      end
      function B.above(a, b)
        return B.adapter.get_node_line(B.path(a)) < B.adapter.get_node_line(B.path(b))
      end]],
      note = "a project with a few files",
    },
    { wait = [[B.ready() and B.shows("a.md main.md zz.txt")]] },

    -- folders
    { lua = [[B.at("docs/a.md")]] },
    { keys = "h", note = "h: to the parent" },
    { expect = [[B.node() == "docs"]] },
    { keys = "h", note = "h: closed" },
    { wait = [[B.shows("docs/", "a.md")]] },
    { keys = "l", note = "l: open" },
    { wait = [[B.shows("a.md")]] },
    { keys = "l", note = "l: into it" },
    { wait = [[(B.node() or ""):find("^docs/") ~= nil]] },
    { lua = [[B.at("docs/a.md")]] },
    { keys = "C", note = "C closes the folder around" },
    { wait = [[B.shows("docs/", "a.md") and B.node() == "docs"]] },
    { keys = "o", note = "o on a folder" },
    { wait = [[B.shows("a.md")]] },
    { keys = "<CR>", note = "Enter on a folder" },
    { wait = [[B.shows("docs/", "a.md")]] },
    { keys = "<CR>" },
    { wait = [[B.shows("a.md")]] },
    { keys = "z", note = "z closes all" },
    { wait = [[B.shows("docs/ main.md", "a.md")]] },
    { lua = [[B.at("docs")]] },
    { keys = "o" },
    { wait = [[B.shows("a.md")]] },
    { keys = "W", note = "W closes all" },
    { wait = [[B.shows("docs/ main.md", "a.md")]] },
    { lua = [[B.at("docs")]] },
    { keys = "o" },
    { wait = [[B.shows("a.md")]] },
    { keys = ":Filetree collapse<CR>", note = ":Filetree collapse" },
    { wait = [[B.shows("docs/ main.md", "a.md")]] },
    { lua = [[B.at("docs")]] },
    { keys = "]s", note = "]s: the next one of the folder" },
    { expect = [[B.node() == "lua"]] },
    { keys = "[s", note = "[s: the one before" },
    { expect = [[B.node() == "docs"]] },
    { lua = [[B.put("later.txt")]] },
    { keys = "R", note = "R reads the disk again" },
    { wait = [[B.shows("later.txt")]] },

    -- order
    { expect = [[B.above("main.md", "zz.txt")]] },
    { keys = "<leader>sO", note = "<leader>sO: the other way round" },
    { wait = [[B.above("zz.txt", "main.md")]] },
    { keys = ":Filetree sort reverse<CR>", note = ":Filetree sort reverse" },
    { wait = [[B.above("main.md", "zz.txt")]] },
    { keys = "<leader>so", note = "<leader>so: by size" },
    { wait = [[B.heard("size")]] },
    { wait = [[B.above("zz.txt", "main.md") or B.above("main.md", "zz.txt")]] },
    { keys = ":Filetree sort<CR>", note = ":Filetree sort: the next one" },
    { wait = [[B.heard("modified")]] },

    -- width
    { lua = [[B.focus() B.w = B.width()]] },
    { keys = "e", note = "e: another width" },
    { wait = [[B.width() ~= B.w]] },
    { lua = [[B.focus() B.w = B.width()]] },
    { keys = "w", note = "w: another width" },
    { wait = [[B.width() ~= B.w]] },
    { keys = ":Filetree resize 41<CR>", note = ":Filetree resize" },
    { wait = [[B.width() == 41]] },

    -- root
    { lua = [[B.at("docs")]] },
    { keys = "+", note = "+: the folder is the root" },
    { wait = [[B.shows("a.md sub/", "main.md")]] },
    { keys = ":Filetree traverse up<CR>", note = ":Filetree traverse up" },
    { wait = [[B.shows("docs/ main.md")]] },
    { lua = [[B.at("docs")]] },
    { keys = ":Filetree traverse down<CR>", note = ":Filetree traverse down" },
    { wait = [[B.shows("a.md sub/", "main.md")]] },
    {
      lua = [[vim.api.nvim_input(":Filetree traverse goto " .. vim.fn.fnameescape(B.dir) .. "<CR>")]],
    },
    { wait = [[B.shows("docs/ main.md")]] },

    -- cwd mode
    { keys = "L", note = "L: the next cwd mode" },
    { wait = [[B.heard("cwd mode: ")]] },
    { keys = ":Filetree cwd toggle<CR>", note = ":Filetree cwd toggle" },
    { keys = ":Filetree cwd mode follow<CR>", note = ":Filetree cwd mode" },
    { lua = [[B.at("docs")]] },
    { keys = ":Filetree cwd status<CR>", note = ":Filetree cwd status" },
    { expect = [[B.heard("mode:   follow")]] },
    { keys = "gp", note = "gp: locked to the folder" },
    { wait = [[vim.fs.normalize(vim.fn.getcwd()) == B.path("docs")]] },
    { keys = ":Filetree cwd status<CR>" },
    { expect = [[B.heard("mode:   lock")]] },
    { keys = ":Filetree cwd unlock<CR>", note = ":Filetree cwd unlock" },
    { lua = [[B.said = {}]] },
    { keys = ":Filetree cwd status<CR>" },
    { expect = [[B.heard("mode: ") and not B.heard("mode:   lock")]] },

    -- open and closed
    { lua = [[vim.cmd.cd(vim.fn.fnameescape(B.dir)) B.focus()]] },
    { keys = "q", note = "q" },
    { wait = [[B.side() == "closed"]] },
    { keys = "<M-l>", note = "<M-l>" },
    { wait = [[B.side() == "left"]] },
    { keys = "<M-l>" },
    { wait = [[B.side() == "closed"]] },
    { keys = "<M-r>", note = "<M-r>" },
    { wait = [[B.side() == "right"]] },
    { keys = "<M-r>" },
    { wait = [[B.side() == "closed"]] },
    { keys = "<M-f>", note = "<M-f>" },
    { wait = [[B.side() == "float" and B.see("main.md")]] },
    { keys = "<M-f>" },
    { wait = [[B.side() == "closed"]] },
    { keys = "<M-c>", note = "<M-c>" },
    { wait = [[B.side() == "here"]] },
    { keys = "<M-c>" },
    { wait = [[B.side() == "closed"]] },
    { keys = ":Filetree toggle<CR>", note = ":Filetree toggle" },
    { wait = [[B.side() == "left"]] },
    { keys = ":Filetree toggle<CR>" },
    { wait = [[B.side() == "closed"]] },
    { expect = [[vim.v.errmsg == ""]], note = "and nothing raised" },
  },
}
