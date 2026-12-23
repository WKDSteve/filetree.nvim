-- Live check on the installed config (task filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor): the keys of
-- the own tree that need marks, a preview, a picker, a real repository and a real language server, pressed in the
-- config of the user, and the marker of the active buffer as that config sets it.
-- A throwaway git repository; nothing of the user's is changed. A skip on CI (config = "user").
return {
  id = "filetree.native-keys-real-config",
  title = "filetree.nvim on the installed config: invert marks, into the preview, find a directory, [g ]g, order by git and diagnostics",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  config = "user",
  sizes = { { rows = 40, cols = 160 } },
  requires = {
    { lua = [[vim.fn.executable("git") == 1]], reason = "no git" },
    {
      lua = [[vim.fn.executable("lua-language-server") == 1]],
      reason = "no lua-language-server on PATH",
    },
  },
  steps = {
    { wait = "package.loaded['lazy'] ~= nil", timeout = 20000, note = "the config started" },
    {
      lua = [[local work = vim.fs.normalize(vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname())))
        .. "/keys_" .. vim.uv.hrtime() .. "/proj"
      _G.work = work
      local function put(rel, lines)
        vim.fn.mkdir(vim.fs.dirname(work .. "/" .. rel), "p")
        vim.fn.writefile(lines, work .. "/" .. rel)
      end
      _G.put = put
      for _, n in ipairs({ "a", "b", "c", "d", "e" }) do put(n .. ".lua", { "local M = {}", "return M" }) end
      put("closed/in.lua", { "return 1" })
      put("deep/er/target_dir/x.lua", { "return 1" })
      put("deep/er/deepest/leaf.lua", { "return 1" })
      _G.git = function(...)
        local r = vim.system({ "git", "-c", "user.name=sheet", "-c", "user.email=sheet@example.invalid",
          "-c", "commit.gpgsign=false", "-c", "core.hooksPath=" .. work .. "/none", ... }, { cwd = work, text = true }):wait()
        assert(r.code == 0, (r.stderr or "") .. (r.stdout or ""))
        return r.stdout
      end
      _G.git("init", "-q"); _G.git("add", "."); _G.git("commit", "-q", "-m", "first")
      put("b.lua", { "local M = {} -- only b", "return M" })
      put("d.lua", { "local M = {}", "return M", "" })
      vim.cmd.cd(vim.fn.fnameescape(work))
      vim.cmd.edit("a.lua")
      _G.editor = vim.api.nvim_get_current_win()
      require("lazy").load({ plugins = { "filetree.nvim" } })
      _G.adapter = require("filetree").adapter()
      _G.adapter.toggle_at("left", { dir = work })
      _G.W = function() return _G.adapter.get_winid() end
      _G.row = function(rel) return _G.adapter.get_node_line(work .. "/" .. rel) end
      _G.on = function(rel)
        vim.api.nvim_set_current_win(_G.W())
        vim.api.nvim_win_set_cursor(_G.W(), { assert(_G.row(rel), rel), 0 })
      end
      _G.at = function()
        local n = _G.adapter.get_current_node()
        return n and vim.fs.normalize(n.path):sub(#work + 2) or nil
      end
      -- the order of the five files on screen
      _G.order = function()
        local out = {}
        for _, n in ipairs({ "a", "b", "c", "d", "e" }) do
          if _G.row(n .. ".lua") then out[#out + 1] = { n, _G.row(n .. ".lua") } end
        end
        table.sort(out, function(x, y) return x[2] < y[2] end)
        return table.concat(vim.tbl_map(function(x) return x[1] end, out))
      end
      _G.marks = require("filetree.features.org.marks")
      -- a message as the config shows it (a toast is a window)
      _G.shown = function(text)
        for _, w in ipairs(vim.api.nvim_list_wins()) do
          local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false)
          if table.concat(lines, "\n"):find(text, 1, true) then return true end
        end
        return vim.fn.execute("messages"):find(text, 1, true) ~= nil
      end
      -- what `<Tab>` opened: the window that shows b.lua (a float, or the editor window in buffer mode)
      _G.preview = function()
        for _, w in ipairs(vim.api.nvim_list_wins()) do
          local text = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), "\n")
          if text:find("only b", 1, true) then return w end
        end
      end]],
      timeout = 30000,
      note = "a repository of five files (two changed) and folders, in the own tree of the config",
    },
    { wait = [[_G.W() ~= nil and _G.row("e.lua") ~= nil]], timeout = 10000 },
    { steady = 1500, timeout = 30000 },

    -- the marker of the active buffer
    {
      lua = [[_G.adapter.expand_node({ path = _G.work .. "/deep" })
      vim.api.nvim_set_current_win(_G.editor); vim.cmd.edit("deep/er/deepest/leaf.lua")
      _G.leaf = "deep/er/deepest/leaf.lua"
      _G.cell = function(rel, text)
        local line = _G.row(rel)
        if not line then return nil end
        vim.cmd.redraw()
        local pos = vim.fn.screenpos(_G.W(), line, 1)
        for c = 0, 30 do
          if pos.row > 0 and vim.fn.screenstring(pos.row, pos.col + c) == text then return c end
        end
      end
]],
      note = "open a file three levels down",
    },
    {
      wait = [[_G.row(_G.leaf) ~= nil and _G.cell(_G.leaf, "▸") ~= nil]],
      timeout = 8000,
      note = "its row shows the marker of the config",
    },
    {
      expect = [[(function()
        local parent = _G.row("deep/er/deepest") and "deep/er/deepest" or "deep/er"
        return _G.cell(_G.leaf, "▸") == _G.cell(parent, "▾") + 1
      end)()]],
      note = "one column right of the arrow of the folder above, not under it",
    },

    -- <leader>mi
    { lua = [[_G.adapter.expand_node({ path = _G.work .. "/closed" })]] },
    { wait = [[_G.row("closed/in.lua") ~= nil]], timeout = 5000 },
    { lua = [[_G.on("closed/in.lua")]] },
    { keys = "m", note = "mark a file in closed/" },
    { lua = [[_G.on("a.lua")]] },
    { keys = "m", note = "and a.lua" },
    { lua = [[_G.adapter.collapse_node({ path = _G.work .. "/closed" })]] },
    { wait = [[_G.row("closed/in.lua") == nil]], timeout = 5000, note = "closed/ is shut again" },
    { lua = [[_G.on("a.lua")]] },
    { keys = "<leader>mi", note = "<leader>mi" },
    {
      expect = [[(function()
        local is = {}
        for _, p in ipairs(_G.marks.get_marked()) do
          is[vim.fs.normalize(p):sub(#_G.work + 2)] = true
        end
        return not is["a.lua"] and is["b.lua"] and is["e.lua"] and is["closed/in.lua"]
      end)()]],
      note = "the visible marks are turned over, the one inside the shut folder stays",
    },
    { lua = "_G.marks.clear_all()" },

    -- <S-Tab>
    { lua = [[_G.on("b.lua");]] },
    { keys = "<S-Tab>", note = "<S-Tab> without a preview" },
    {
      wait = [[_G.shown("No preview open") and vim.api.nvim_get_current_win() == _G.W()]],
      timeout = 5000,
      note = "says that there is none",
    },
    { keys = "<Tab>", note = "<Tab>: the preview" },
    { wait = [[_G.preview() ~= nil]], timeout = 8000 },
    { keys = "<S-Tab>", note = "<S-Tab>" },
    {
      wait = [[vim.api.nvim_get_current_win() == _G.preview()]],
      timeout = 5000,
      note = "the cursor is in the preview",
    },
    { lua = "vim.api.nvim_set_current_win(_G.W())", note = "back in the tree" },
    {
      lua = [[if _G.preview() then vim.api.nvim_input("<Tab>") end]],
      note = "a float is gone by now; in buffer mode <Tab> ends the preview",
    },
    {
      wait = [[_G.preview() == nil]],
      timeout = 5000,
      note = "the window shows what it showed before",
    },

    -- <leader>fd
    { lua = [[_G.on("a.lua")]] },
    { keys = "<leader>fd", note = "<leader>fd" },
    {
      wait = [[vim.api.nvim_get_current_win() ~= _G.W()]],
      timeout = 10000,
      note = "the picker of the config",
    },
    { steady = 800, timeout = 8000 },
    { input = "/target_dir<CR>", note = "to the folder in the list" },
    { steady = 800, timeout = 8000 },
    { input = "<CR>" },
    {
      wait = [[_G.at() == "deep/er/target_dir"]],
      timeout = 8000,
      note = "the pick is revealed in the tree",
    },

    -- [g ]g
    { lua = [[_G.on("a.lua")]] },
    { keys = "]g", note = "]g" },
    { wait = [[_G.at() == "b.lua"]], timeout = 8000, note = "the next changed file" },
    { keys = "]g" },
    { wait = [[_G.at() == "d.lua"]], timeout = 5000 },
    { keys = "]g" },
    { wait = [[_G.at() == "b.lua"]], timeout = 5000, note = "it wraps" },
    { keys = "[g" },
    { wait = [[_G.at() == "d.lua"]], timeout = 5000, note = "[g the other way" },
    { keys = "2]g" },
    { wait = [[_G.at() == "d.lua"]], timeout = 5000, note = "2]g goes two on" },

    -- <leader>og
    { expect = [[_G.order() == "abcde"]] },
    { keys = "<leader>og", note = "<leader>og" },
    { wait = [[_G.order() == "bdace"]], timeout = 8000, note = "the changed files first" },
    {
      lua = [[_G.put("e.lua", { "local M = {}", "return M", "" }); _G.git("add", "e.lua")
      vim.api.nvim_exec_autocmds("FocusGained", {})]],
      note = "a third file is staged in another program, back to the editor",
    },
    { wait = [[_G.order() == "bdeac"]], timeout = 15000, note = "the order follows" },
    { keys = "<leader>og" },
    { wait = [[_G.order() == "abcde"]], timeout = 8000, note = "again: the order of the names" },

    -- <leader>od
    {
      lua = [[vim.api.nvim_set_current_win(_G.editor); vim.cmd.edit("c.lua")
      _G.ed = vim.api.nvim_get_current_buf()]],
    },
    {
      wait = [[(function()
        local c = vim.lsp.get_clients({ bufnr = _G.ed, name = "lua_ls" })[1]
        return c ~= nil and c.initialized == true
      end)()]],
      timeout = 60000,
      note = "lua_ls serves c.lua",
    },
    { lua = [[_G.on("a.lua")]] },
    { keys = "<leader>od", note = "<leader>od" },
    {
      lua = [[vim.api.nvim_buf_set_lines(_G.ed, 0, -1, false, { "local M = {", "return M" })]],
      note = "break c.lua",
    },
    {
      wait = [[#vim.diagnostic.get(_G.ed, { severity = vim.diagnostic.severity.ERROR }) > 0]],
      timeout = 60000,
      note = "lua_ls reports the error",
    },
    {
      wait = [[_G.order():sub(1, 1) == "c"]],
      timeout = 15000,
      note = "the broken file moves to the top",
    },
    { keys = "<leader>od" },
    { wait = [[_G.order() == "abcde"]], timeout = 8000, note = "again: the order of the names" },
  },
}
