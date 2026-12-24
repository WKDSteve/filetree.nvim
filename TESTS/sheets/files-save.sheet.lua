-- Feature sheet: save from the tree (`<C-s>`, `<M-s>`) and delete a buffer in the buffers view (`dd`).
-- Automated, in a child editor with a UI attached: a changed file is written although the cursor stays in the tree, the
-- one in the editor window or the one under the cursor, and no other. `dd` takes the buffer off the list and leaves the
-- file on the disk; a buffer with changes stays.
return {
  id = "filetree.files-save",
  title = "filetree.nvim: save a file from the tree, delete a buffer from the buffers view",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  feature = "filetree.files-save",
  engine = "rpc",
  minit = "TESTS/minimal_init_sheet_files.lua",
  sizes = { { rows = 24, cols = 90 } },
  steps = {
    {
      lua = [[B.start({ files = { "a.txt", "b.txt", "c.txt" } })
      function B.edit(rel, text)
        vim.api.nvim_win_call(B.editor, function()
          vim.cmd.edit(rel)
          if text then vim.api.nvim_buf_set_lines(0, 0, -1, false, { text }) end
        end)
      end
      vim.o.hidden = true
      vim.o.fileformats = "unix" -- a file of one line without an end is a "dos" one on Windows otherwise
      B.edit("a.txt", "A2") B.edit("b.txt", "B2")]],
      note = "a.txt and b.txt changed, b.txt in the editor window",
    },
    { wait = [[B.ready() and B.shows("a.txt b.txt c.txt")]] },
    {
      expect = [[B.cat("a.txt") == "a.txt" and B.cat("b.txt") == "b.txt"]],
      note = "not written yet",
    },
    { lua = [[B.at("c.txt")]] },
    { keys = "<M-s>", note = "<M-s> on a file that is not open" },
    { expect = [[B.heard("not loaded")]] },
    { keys = "<C-s>", note = "<C-s>" },
    { wait = [[B.cat("b.txt") == "B2\n"]], note = "the file in the window is written" },
    { expect = [[B.cat("a.txt") == "a.txt" and B.back()]], note = "the other one is not" },
    { lua = [[B.at("a.txt")]] },
    { keys = "<M-s>", note = "<M-s> on a.txt" },
    { wait = [[B.cat("a.txt") == "A2\n"]], note = "the file under the cursor is written" },

    -- the buffers view
    { lua = [[B.edit("c.txt", "C2") B.focus()]] },
    { keys = '"', note = "the next view: buffers" },
    {
      wait = [[vim.b[vim.api.nvim_win_get_buf(B.tree())].filetree_view == "buffers" and B.shows("a.txt b.txt c.txt")]],
    },
    { lua = [[B.focus() vim.fn.search("a.txt")]] },
    { keys = "dd", note = "dd" },
    { wait = [[B.shows("b.txt", "a.txt")]], note = "a.txt is off the list" },
    {
      expect = [[vim.fn.buflisted(B.path("a.txt")) == 0 and B.cat("a.txt") == "A2\n"]],
      note = "the file is not touched",
    },
    { lua = [[B.focus() vim.fn.search("c.txt") B.said = {}]] },
    { input = "dd", note = "dd on one with changes" },
    { wait = [[#B.said > 0 or B.asks("c.txt")]], note = "it does not go silently" },
    { input = "<Esc>" },
    { wait = [[B.back()]] },
    {
      expect = [[vim.fn.buflisted(B.path("c.txt")) == 1 and B.cat("c.txt") == "c.txt"]],
      note = "still there, with its changes",
    },
  },
}
