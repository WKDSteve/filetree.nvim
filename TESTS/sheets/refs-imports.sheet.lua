-- Feature sheet: moving a TypeScript file, a folder of them and a file with unsaved text, and deleting one that is still
-- imported (`refs.providers.ts_js` and `refs.outgoing_links` on).
-- Automated, in a child editor with a UI attached, with the trash of `B.own_trash`: `M` moves the entry; the imports of
-- it follow, and its own imports lead to the same files as before. The question before a delete names the files that
-- still import it, and they stay as they are.
return {
  id = "filetree.refs-imports",
  title = "filetree.nvim: imports of and in a moved script, a moved folder and a file with unsaved text",
  task = "filetree.nvim/references-match-what-neotree-fs-refactor-nvim-does",
  feature = "filetree.refs",
  engine = "rpc",
  minit = "TESTS/minimal_init_sheet_files.lua",
  sizes = { { rows = 24, cols = 110 } },
  steps = {
    {
      lua = [[B.own_trash()
      B.start({
        files = { ".git/", "src/page.ts", "src/draft.ts", "src/y.ts", "src/main.ts", "src/widgets/a.ts", "src/widgets/deep/b.ts", "z.ts", "lib/ui/keep.ts" },
        text = {
          ["src/page.ts"] = 'import { y } from "./y"\nimport { z } from "../z"\n',
          ["src/draft.ts"] = 'import { y } from "./y"\n',
          ["src/widgets/a.ts"] = 'import { b } from "./deep/b"\nimport { y } from "../y"\n',
          ["src/widgets/deep/b.ts"] = 'import { a } from "../a"\n',
          ["src/main.ts"] = 'import "./page"\nimport "./widgets/a"\nimport "./widgets/deep/b"\n',
        },
        open = { "src" },
        setup = {
          refs = {
            on_move = "auto",
            providers = { ts_js = true },
            outgoing_links = { enabled = true },
          },
        },
      })]],
      note = "a project of scripts that import each other",
    },
    { wait = [[B.ready() and B.shows("src/ page.ts draft.ts main.ts z.ts")]] },

    -- a file
    { lua = [[B.at("src/page.ts")]] },
    { input = "M", note = "M on src/page.ts" },
    { wait = [[B.prompts("Move page.ts to:")]] },
    { input = "lib/ui<CR>" },
    {
      wait = [[B.cat("lib/ui/page.ts") == 'import { y } from "../../src/y"\nimport { z } from "../../z"\n']],
      timeout = 10000,
      note = "its own imports lead to the same files",
    },
    {
      wait = [[(B.cat("src/main.ts") or ""):find('import "../lib/ui/page"', 1, true) ~= nil]],
      timeout = 10000,
      note = "and the import of it leads to the new place",
    },

    -- a folder
    { lua = [[B.focus() B.at("src/widgets")]] },
    { input = "M", note = "M on src/widgets" },
    { wait = [[B.prompts("Move widgets to:")]] },
    { input = "lib<CR>" },
    {
      wait = [[B.cat("src/main.ts") == 'import "../lib/ui/page"\nimport "../lib/widgets/a"\nimport "../lib/widgets/deep/b"\n']],
      timeout = 10000,
      note = "the imports of the files below it follow",
    },
    {
      wait = [[B.cat("lib/widgets/a.ts") == 'import { b } from "./deep/b"\nimport { y } from "../../src/y"\n']],
      timeout = 10000,
      note = "an import out of the folder is rewritten, one inside of it stays",
    },
    { expect = [[B.cat("lib/widgets/deep/b.ts") == 'import { a } from "../a"\n']] },

    -- unsaved text
    {
      lua = [[vim.api.nvim_win_call(B.editor, function()
        vim.cmd.edit(vim.fn.fnameescape(B.path("src/draft.ts")))
        vim.api.nvim_buf_set_lines(0, 0, 0, false, { "// unsaved" })
      end)
      B.focus() B.at("src/draft.ts")]],
      note = "src/draft.ts is open, with unsaved text",
    },
    { input = "M" },
    { wait = [[B.prompts("Move draft.ts to:")]] },
    { input = "lib/ui<CR>" },
    {
      wait = [[(function()
        local buf = vim.fn.bufnr(B.path("lib/ui/draft.ts"))
        return buf > 0 and vim.bo[buf].modified
          and table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n") == '// unsaved\nimport { y } from "../../src/y"'
      end)()]],
      timeout = 10000,
      note = "the import is updated in the buffer, which keeps its unsaved text",
    },
    {
      expect = [[(B.cat("lib/ui/draft.ts") or ""):find("unsaved", 1, true) == nil]],
      note = "nothing was saved behind the user's back",
    },

    -- moved by another program
    {
      lua = [[assert(vim.uv.fs_rename(B.path("z.ts"), B.path("src/z.ts"))) B.focus()]],
      note = "z.ts is moved outside of the tree",
    },
    { keys = ":Filetree refs moved z.ts src/z.ts<CR>", note = ":Filetree refs moved" },
    {
      wait = [[(B.cat("lib/ui/page.ts") or ""):find('import { z } from "../../src/z"', 1, true) ~= nil]],
      timeout = 10000,
      note = "the import of it follows",
    },

    -- delete
    { lua = [[B.focus() B.at("src/y.ts")]] },
    { input = "d", note = "d on src/y.ts" },
    {
      wait = [[B.ripe("still refer to it")]],
      timeout = 10000,
      note = "the question names the files that import it",
    },
    { input = "<Esc>" },
    { wait = [[B.back()]] },
    {
      expect = [[B.cat("src/y.ts") ~= nil and B.trash() == "" and vim.v.errmsg == ""]],
      note = "nothing was deleted, and nothing raised",
    },
  },
}
