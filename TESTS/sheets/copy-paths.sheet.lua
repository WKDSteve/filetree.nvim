-- Feature sheet: names, paths, lists, `require` lines and Markdown links of entries, copied from the tree.
-- Automated, in a child editor with a UI attached: each key and each command puts the text a person would paste into
-- the clipboard, which is a table here. `:Filetree copy pick` shows the formats, Enter copies the chosen one and `<Esc>`
-- none. The list written to a file and the link put into the open file are looked at on the disk and in the buffer.
return {
  id = "filetree.copy-paths",
  title = "filetree.nvim: copy names, paths, lists, require lines and Markdown links",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  feature = "filetree.copy-paths",
  engine = "rpc",
  minit = "TESTS/minimal_init_sheet_files.lua",
  sizes = { { rows = 24, cols = 90 } },
  steps = {
    {
      lua = [[B.start({
        files = { ".git/", "lua/mod/init.lua", "lua/mod/part.lua", "docs/a.md", "docs/sub/b.md", "main.md" },
        text = { ["main.md"] = "one\ntwo\nthree\nfour\n" },
        open = { "lua", "lua/mod", "docs" },
        native = { group_empty_dirs = false },
      })
      vim.env.REPOS_DIR = B.dir
      vim.api.nvim_win_call(B.editor, function() vim.cmd.edit("main.md") end)
      -- `vim.ui.input` as ui.nvim draws it: the one of Neovim holds the whole editor until it is answered
      vim.ui.input = function(opts, cb)
        require("ui.kit").input({ title = opts.prompt, default = opts.default, on_submit = cb, on_cancel = function() cb(nil) end })
      end
      -- what was copied: <P> for the project folder, | between lines
      function B.copied()
        return ((B.clip or ""):gsub("\\", "/"):gsub(vim.pesc(B.dir), "<P>"):gsub("\n$", ""):gsub("\n", "|"))
      end
      -- it is this, or holds this and not that; forgotten then, so that the next one starts from nothing
      function B.took(want)
        if B.copied() ~= want then return false end
        B.clip = nil
        return true
      end
      function B.part(has, without)
        local text = B.copied()
        if not text:find(has, 1, true) or (without and text:find(without, 1, true)) then return false end
        B.clip = nil
        return true
      end]],
      note = "a project with Lua modules and Markdown files, main.md open",
    },
    { wait = [[B.ready() and B.shows("a.md main.md")]] },

    -- one path, by key and by command
    { lua = [[B.at("docs/a.md")]] },
    { keys = [[[a]], note = "[a: the whole path" },
    { wait = [[B.took("<P>/docs/a.md")]] },
    { keys = [[]a]], note = "]a: its folder" },
    { wait = [[B.took("<P>/docs")]] },
    { keys = [[[R]], note = "[R: the project" },
    { wait = [[B.took("<P>")]] },
    { keys = [[]R]], note = "]R: from the project" },
    { wait = [[B.took("docs/a.md")]] },
    { keys = [[]b]], note = "]b: from the open file" },
    { wait = [[B.took("./docs/a.md") or B.took("docs/a.md")]] },
    { keys = [[[e]], note = "[e: from a variable" },
    { wait = [[B.took("$REPOS_DIR/docs/a.md")]] },
    { keys = [[:Filetree copy absolute<CR>]] },
    { wait = [[B.took("<P>/docs/a.md")]] },
    { keys = [[:Filetree copy absolute_raw<CR>]] },
    { wait = [[B.took("<P>/docs/a.md")]] },
    { keys = [[:Filetree copy dirname<CR>]] },
    { wait = [[B.took("<P>/docs")]] },
    { keys = [[:Filetree copy name<CR>]] },
    { wait = [[B.took("a.md")]] },
    { keys = [[:Filetree copy stem<CR>]] },
    { wait = [[B.took("a")]] },
    { keys = [[:Filetree copy uri<CR>]] },
    {
      wait = [[B.took("file://" .. (B.dir:sub(1, 1) == "/" and "" or "/") .. "<P>/docs/a.md")]],
      note = "three slashes before a drive letter, too",
    },
    { keys = [[:Filetree copy project_root<CR>]] },
    { wait = [[B.took("<P>")]] },
    { keys = [[:Filetree copy project_relative<CR>]] },
    { wait = [[B.took("docs/a.md")]] },
    { keys = [[:Filetree copy env_rooted<CR>]] },
    { wait = [[B.took("$REPOS_DIR/docs/a.md")]] },
    { keys = [[:Filetree copy relative<CR>]] },
    { wait = [[B.took("docs/a.md") or B.took("./docs/a.md")]] },
    { keys = [[:Filetree copy buffer_relative<CR>]] },
    { wait = [[B.took("docs/a.md") or B.took("./docs/a.md")]] },
    { keys = [[:Filetree copy line<CR>]], note = ":Filetree copy line, the file open nowhere" },
    { wait = [[B.took("docs/a.md")]], note = "the path alone" },
    { expect = [[B.heard("not open in a window")]], note = "and it says why" },
    { lua = [[vim.api.nvim_win_set_cursor(B.editor, { 3, 0 }) B.at("main.md")]] },
    { keys = [[:Filetree copy line<CR>]], note = "main.md, open with the cursor in line 3" },
    { wait = [[B.took("main.md:3")]] },
    { lua = [[vim.api.nvim_win_set_cursor(B.editor, { 1, 0 }) B.at("docs")]] },
    { keys = [[:Filetree copy line<CR>]], note = "a folder" },
    { wait = [[B.took("docs")]] },
    { lua = [[B.at("docs/a.md")]] },
    { input = [[:Filetree copy pick<CR>]], note = ":Filetree copy pick" },
    { wait = [[B.asks("Copy path")]] },
    { input = "<Esc>" },
    { wait = [[B.back()]] },
    { expect = [[B.clip == nil]], note = "nothing copied" },
    { input = [[:Filetree copy pick<CR>]] },
    { wait = [[B.asks("Copy path")]] },
    { input = [[<CR>]] },
    { wait = [[B.back() and B.part("a.md")]] },

    -- lists
    { lua = [[B.at("docs")]] },
    { keys = [[[f]], note = "[f: the files below, whole paths" },
    { wait = [[B.took("<P>/docs/a.md|<P>/docs/sub/b.md")]] },
    { keys = [[]f]], note = "]f: relative" },
    { wait = [[B.part("sub/b.md", "<P>")]] },
    { keys = [[[F]], note = "[F: the folders" },
    { wait = [[B.part("<P>/docs/sub", "a.md")]] },
    { keys = [[]F]], note = "]F: relative" },
    { wait = [[B.part("sub", "<P>")]] },
    { keys = [[:Filetree filelist files abs<CR>]] },
    { wait = [[B.took("<P>/docs/a.md|<P>/docs/sub/b.md")]] },
    { keys = [[:Filetree filelist files rel<CR>]] },
    { wait = [[B.part("sub/b.md", "<P>")]] },
    { keys = [[:Filetree filelist dirs abs<CR>]] },
    { wait = [[B.part("<P>/docs/sub", "a.md")]] },
    { keys = [[:Filetree filelist dirs rel<CR>]] },
    { wait = [[B.part("sub", "<P>")]] },
    { input = [[:Filetree filelist save<CR>]], note = ":Filetree filelist save" },
    { wait = [[vim.api.nvim_get_mode().mode ~= "n" and B.see("Save file list to")]] },
    { input = "<Esc><Esc>" },
    { wait = [[B.back()]] },
    { expect = [[B.cat("file-list.txt") == nil]], note = "nothing written" },
    { input = [[:Filetree filelist save<CR>]] },
    { wait = [[vim.api.nvim_get_mode().mode ~= "n" and B.see("Save file list to")]] },
    { input = [[<CR>]], note = "the file has the list" },
    { wait = [[(B.cat("file-list.txt") or ""):find("sub/b.md", 1, true) ~= nil]] },

    -- require
    { lua = [[B.at("lua/mod/part.lua")]] },
    { keys = [[rq]], note = "rq" },
    { wait = [[B.part("mod.part")]] },
    { keys = [[:Filetree require<CR>]] },
    { wait = [[B.part("mod.part")]] },
    { keys = [[:Filetree require relative<CR>]] },
    { wait = [[B.part("part")]] },

    -- Markdown links
    { lua = [[B.at("docs/a.md")]] },
    { keys = [[ML]], note = "ML" },
    { wait = [[B.part("docs/a.md)")]] },
    { keys = [[:Filetree mdlink<CR>]] },
    { wait = [[B.part("docs/a.md)")]] },
    { keys = [[MI]], note = "MI: into the open file" },
    {
      wait = [[(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(B.editor), 0, 1, false)[1] or ""):find("docs/a.md", 1, true) ~= nil]],
    },
    {
      lua = [[vim.api.nvim_win_call(B.editor, function() vim.cmd("silent edit!") end) B.at("docs/a.md")]],
    },
    { keys = [[:Filetree mdlink insert<CR>]] },
    {
      wait = [[(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(B.editor), 0, 1, false)[1] or ""):find("docs/a.md", 1, true) ~= nil]],
    },
    { lua = [[B.at("docs")]] },
    { keys = [[MR]], note = "MR: all below the folder" },
    { wait = [[B.part("sub/b.md)")]] },
    { keys = [[:Filetree mdlink recursive<CR>]] },
    { wait = [[B.part("sub/b.md)")]] },
    { lua = [[B.at("main.md")]] },
    { keys = "m" },
    { lua = [[B.at("docs/a.md")]] },
    { keys = "m" },
    { keys = [[MM]], note = "MM: the marked ones" },
    { wait = [[B.part("main.md)")]] },
    { keys = [[:Filetree mdlink marked<CR>]] },
    { wait = [[B.part("main.md)")]] },
    { expect = [[vim.v.errmsg == ""]], note = "and nothing raised" },
  },
}
