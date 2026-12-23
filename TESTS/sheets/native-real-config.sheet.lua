-- Live check on the installed config (task filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor): the specs and the feature sheets
-- of the own tree run with stand-ins for gitsuite.nvim and a language server; here they are the real ones of the
-- config. A throwaway git repository with a Lua file that has a committed change:
-- * `"` walks the views of the config, and the bar names each one
-- * the view git lists the changed file; `gd` opens gitsuite's diff against HEAD (a window in diff mode), `gB` its
--   blame (a gitsuite-blame buffer)
-- * the view symbols, answered by the real lua_ls: the functions of the file are rows, moving the cursor in the
--   editor moves the cursor of the tree, <CR> on a symbol jumps to it
-- * at 32 columns the titles of the bar are cut, still all different
-- Left for a person: whether the bar reads well in the colorscheme (shots), a server that answers a flat list,
-- diagnostics while typing, buffers `dd` on a terminal, the trash and the preview branches.
local GIT = [[(function(...)
  local r = vim.system({ "git", "-c", "user.name=sheet", "-c", "user.email=sheet@example.invalid", ... },
    { cwd = _G.work, text = true }):wait()
  assert(r.code == 0, (r.stderr or "") .. (r.stdout or ""))
end)]]

return {
  id = "filetree.native-real-config",
  title = "filetree.nvim on the installed config: the views, gd/gB with gitsuite, symbols with lua_ls",
  task = "filetree.nvim/abnahme-runde-filetree-nvim-im-echten-editor",
  config = "user",
  sizes = { { rows = 30, cols = 140 } },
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
        .. "/realcfg_" .. vim.uv.hrtime() .. "/proj"
      vim.fn.mkdir(work .. "/lua", "p")
      _G.work = work
      local file = work .. "/lua/sheet_mod.lua"
      vim.fn.writefile({ "local M = {}", "", "local function alpha()", "  return 1", "end", "",
        "function M.beta()", "  return alpha()", "end", "", "return M" }, file)
      local git = ]]
        .. GIT
        .. [[
      git("init", "-q")
      git("add", ".")
      git("commit", "-q", "-m", "first")
      vim.fn.writefile({ "local M = {}", "", "local function alpha()", "  return 2", "end", "",
        "function M.beta()", "  return alpha()", "end", "", "return M" }, file)
      vim.cmd.cd(vim.fn.fnameescape(work))
      vim.cmd.edit(vim.fn.fnameescape(file))
      _G.file = file]],
      timeout = 30000,
      note = "a repository with one Lua file, changed since its commit, open in the editor",
    },
    {
      lua = [[require("lazy").load({ plugins = { "filetree.nvim", "gitsuite.nvim" } })
      _G.adapter = require("filetree").adapter()
      _G.adapter.toggle_at("left", { dir = _G.work })
      _G.W = function()
        local w = _G.adapter.get_winid()
        if not w then
          _G.adapter.toggle_at("left", { dir = _G.work })
          w = _G.adapter.get_winid()
        end
        return w
      end
      _G.sw = require("filetree.features.nav.source_switcher")
      _G.rows = function()
        local out = {}
        for _, line in ipairs(vim.api.nvim_buf_get_lines(_G.adapter.get_bufnr(), 0, -1, false)) do
          out[#out + 1] = vim.trim(line)
        end
        return table.concat(out, " | ")
      end
      _G.bar = function()
        return vim.api.nvim_eval_statusline(vim.wo[_G.W()].winbar, { winid = _G.W(), use_winbar = true, maxwidth = 400 }).str
      end
      _G.row_of = function(text)
        for i, line in ipairs(vim.api.nvim_buf_get_lines(_G.adapter.get_bufnr(), 0, -1, false)) do
          if line:find(text, 1, true) then return i end
        end
      end]],
      timeout = 30000,
      note = "the own tree of the config (adapter native) on the left",
    },
    {
      expect = [[require("filetree").config().adapter == "native"]],
      note = "the config uses the own tree",
    },
    { expect = [[#_G.sw.sources() >= 4]], note = "the config has several views" },

    -- the views by key, the bar names each
    { lua = [[vim.api.nvim_set_current_win(_G.W()); _G.seen = { _G.sw.current() }]] },
    { keys = '"' },
    { lua = [[_G.seen[#_G.seen + 1] = _G.sw.current()]] },
    { keys = '"' },
    { lua = [[_G.seen[#_G.seen + 1] = _G.sw.current()]] },
    {
      expect = [=[_G.seen[1] ~= _G.seen[2] and _G.seen[2] ~= _G.seen[3]]=],
      note = '" goes from one view to the next',
    },
    { shot = "bar" },

    -- the view git: gd and gB with the real gitsuite
    { lua = [[_G.sw.switch("git")]] },
    {
      wait = [[_G.row_of("sheet_mod.lua") ~= nil]],
      timeout = 15000,
      note = "the changed file is in the view git",
    },
    { shot = "git" },
    {
      lua = [[vim.api.nvim_set_current_win(_G.W())
      vim.api.nvim_win_set_cursor(_G.W(), { _G.row_of("sheet_mod.lua"), 0 })]],
    },
    { keys = "gd" },
    {
      wait = [[(function() for _, w in ipairs(vim.api.nvim_list_wins()) do if vim.wo[w].diff then return true end end end)()]],
      timeout = 15000,
      note = "gd: gitsuite shows the diff against HEAD (a window in diff mode)",
    },
    { shot = "gd" },
    {
      lua = [[vim.cmd("silent! diffoff!"); vim.cmd("silent! only"); _G.W()
      _G.sw.switch("git")]],
    },
    { wait = [[_G.row_of("sheet_mod.lua") ~= nil]], timeout = 15000 },
    {
      lua = [[vim.api.nvim_set_current_win(_G.W())
      vim.api.nvim_win_set_cursor(_G.W(), { _G.row_of("sheet_mod.lua"), 0 })]],
    },
    { keys = "gB" },
    {
      wait = [[(function() for _, b in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_is_loaded(b) and vim.bo[b].filetype == "gitsuite-blame" then return true end end end)()]],
      timeout = 15000,
      note = "gB: gitsuite's blame",
    },
    { shot = "gB" },

    -- the view symbols with the real lua_ls
    -- gB left the tree window; for 3 s close_on_open takes the next file shown for an open from the
    -- tree and closes it, unless a key was typed in between. A person always types one before the
    -- next file; the :edit below comes from Lua, so the sheet types the key itself. Without it the
    -- tree closed right after the switch below whenever the gB picture took less than 3 s.
    { keys = "<Esc>", note = "a key after gB, as a person types before opening the next file" },
    {
      lua = [[vim.cmd("silent! only"); vim.cmd.edit(vim.fn.fnameescape(_G.file))
      _G.W(); _G.sw.switch("symbols")]],
    },
    {
      wait = [[_G.row_of("alpha") ~= nil and _G.row_of("beta") ~= nil]],
      timeout = 60000,
      note = "lua_ls answered: the functions are rows of the tree",
    },
    { shot = "symbols" },
    {
      lua = [[local ed
      for _, w in ipairs(vim.api.nvim_list_wins()) do if vim.api.nvim_win_get_buf(w) == vim.fn.bufnr(_G.file) then ed = w end end
      _G.editor = assert(ed, "no editor window")
      vim.api.nvim_set_current_win(_G.editor)
      ]],
      note = "the editor window has the focus",
    },
    { keys = "gg7j", note = "the cursor in the editor goes into beta, by keys" },
    {
      wait = [[vim.api.nvim_win_get_cursor(_G.W())[1] == _G.row_of("beta")]],
      timeout = 5000,
      note = "the cursor of the tree follows to beta",
    },
    {
      lua = [[vim.api.nvim_set_current_win(_G.W()); vim.api.nvim_win_set_cursor(_G.W(), { _G.row_of("alpha"), 0 })]],
    },
    { keys = "<CR>" },
    {
      wait = [[vim.api.nvim_get_current_buf() == vim.fn.bufnr(_G.file) and vim.api.nvim_win_get_cursor(0)[1] == 3]],
      timeout = 5000,
      note = "<CR> on alpha jumps to its line in the editor",
    },

    -- a narrow tree
    { lua = [[vim.api.nvim_win_set_width(_G.W(), 32)]] },
    {
      expect = [[(function()
        local names = {}
        for _, s in ipairs(_G.sw.sources()) do names[#names + 1] = s end
        local bar = _G.bar()
        local parts = vim.split(vim.trim(bar), "%s+")
        local seen = {}
        for _, p in ipairs(parts) do if seen[p] then return false end seen[p] = true end
        return #parts >= #names and vim.fn.strdisplaywidth(bar) <= 32
      end)()]],
      note = "at 32 columns every view keeps a title of its own, and the bar fits",
    },
    { shot = "narrow" },
  },
  judge = {
    "The bar of the views reads well in the colorscheme: the view on screen stands out, the others are readable",
    "At 32 columns the titles are cut but still tell the views apart",
  },
}
