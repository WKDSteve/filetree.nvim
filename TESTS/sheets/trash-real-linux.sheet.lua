-- The real trash programs of Linux behind `d` and `U` (task filetree.nvim/abnahme-trash-and-undo-on-a-real-desktop): what
-- `filetree.trash` checks with stand-ins, here with the real `gio` and the real `trash-put`. The trash is a throwaway
-- one: both programs put a file below $XDG_DATA_HOME, which is a folder of this sheet, and the session bus is out of
-- reach, so `gio trash --restore` cannot ask the desktop for the user's own trash and the item comes back by its record.
-- Three marked files go in one go after "Delete all at once", each with a record of its place, and `U` brings them back;
-- then the same with `gio` off the PATH, where `U` once did nothing (`filetree.nvim@2e54908`).
-- No `feature` (`filetree.trash` has its sheet): skipped on every other system.
-- Left for a person: the trash of the running desktop, seen in its file manager.
return {
  id = "filetree.trash-real-linux",
  title = "filetree.nvim: d and U with the real gio and trash-put, in a throwaway trash",
  task = "filetree.nvim/abnahme-trash-and-undo-on-a-real-desktop",
  engine = "rpc",
  sizes = { { rows = 24, cols = 100 } },
  requires = {
    {
      lua = [[vim.fn.has("linux") == 1 and vim.fn.has("wsl") == 0]],
      reason = "the trash programs of Linux",
    },
    { lua = [[vim.fn.executable("gio") == 1]], reason = "no gio" },
    { lua = [[vim.fn.executable("trash-put") == 1]], reason = "no trash-put (trash-cli)" },
  },
  steps = {
    {
      lua = [[vim.opt.shortmess:append("IAF"); vim.o.laststatus = 0; vim.o.swapfile = false; vim.g.have_nerd_font = false; vim.o.cmdheight = 3
      local top = vim.fs.normalize(vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname()))) .. "/trash_" .. vim.uv.hrtime()
      local work = top .. "/proj"
      vim.fn.mkdir(work, "p")
      vim.fn.mkdir(top .. "/data", "p")
      vim.env.XDG_DATA_HOME = top .. "/data"
      vim.env.DBUS_SESSION_BUS_ADDRESS = "unix:path=" .. top .. "/no-bus"
      -- a PATH with trash-put alone
      vim.fn.mkdir(top .. "/bin", "p")
      assert(vim.uv.fs_symlink(vim.fn.exepath("trash-put"), top .. "/bin/trash-put"))
      _G.only_trash_put = function() vim.env.PATH = top .. "/bin" end
      -- a question nobody picked ignores the first half second of keys
      require("lib.nvim.ui.kit.confirm").ASK_HOTKEY_GRACE_MS = 0
      _G.files = { "one.log", "two words.log", "drei ä.log" }
      for _, n in ipairs(_G.files) do vim.fn.writefile({ "text of " .. n }, work .. "/" .. n) end
      vim.cmd.cd(vim.fn.fnameescape(work))
      _G.notes = {}
      vim.notify = function(msg) _G.notes[#_G.notes + 1] = tostring(msg) end
      _G.said = function(text) return table.concat(_G.notes, "\n"):find(text, 1, true) ~= nil end
      _G.all = function(check)
        for _, n in ipairs(_G.files) do if not check(n) then return false end end
        return true
      end
      _G.back = function(n)
        local path = work .. "/" .. n
        return vim.uv.fs_stat(path) ~= nil and vim.fn.readfile(path)[1] == "text of " .. n
      end
      -- in the trash with its text, and with a record that names its place
      _G.trashed = function(n)
        local file, info = top .. "/data/Trash/files/" .. n, top .. "/data/Trash/info/" .. n .. ".trashinfo"
        return vim.uv.fs_stat(work .. "/" .. n) == nil
          and vim.uv.fs_stat(file) ~= nil
          and vim.fn.readfile(file)[1] == "text of " .. n
          and vim.uv.fs_stat(info) ~= nil
          and vim.uri_decode(table.concat(vim.fn.readfile(info), "\n")):find("Path=" .. work .. "/" .. n .. "\n", 1, true) ~= nil
      end
      _G.empty = function()
        local left = {}
        for _, sub in ipairs({ "files", "info" }) do
          vim.list_extend(left, vim.fn.readdir(top .. "/data/Trash/" .. sub))
        end
        return #left == 0
      end
      _G.asks = function(text)
        local win = vim.api.nvim_get_current_win()
        if vim.api.nvim_win_get_config(win).relative == "" then return false end
        return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find(text, 1, true) ~= nil
      end
      -- the trash programs that were started
      _G.started = {}
      local system = vim.system
      vim.system = function(cmd, ...)
        local name = type(cmd) == "table" and vim.fs.basename(cmd[1]) or ""
        if (name == "gio" or name == "trash-put") and not vim.tbl_contains(cmd, "--restore") then
          _G.started[#_G.started + 1] = name
        end
        return system(cmd, ...)
      end
      require("filetree").setup({
        adapter = "native",
        native = { group_empty_dirs = false },
        features = {
          git_status = { enabled = false },
          marks = { enabled = true },
          trash = { enabled = true, confirm = true },
        },
      })
      _G.adapter = require("filetree").adapter()
      _G.adapter.toggle_at("left", { dir = work })
      _G.win = _G.adapter.get_winid()
      vim.api.nvim_set_current_win(_G.win)
      _G.row = function(n) return _G.adapter.get_node_line(work .. "/" .. n) end
      _G.mark = function()
        _G.notes, _G.started = {}, {}
        vim.api.nvim_set_current_win(_G.win)
        for _, n in ipairs(_G.files) do
          vim.api.nvim_win_set_cursor(_G.win, { assert(_G.row(n), n), 0 })
          vim.api.nvim_feedkeys("m", "xm", false)
        end
      end]],
      note = "three files in the own tree; the trash is a folder of this sheet",
    },
    { wait = [[_G.all(_G.row)]], timeout = 5000 },

    { lua = [[_G.mark()]], note = "mark the three" },
    { expect = [[require("filetree.features.org.marks").count() == 3]] },
    { keys = "d", note = "d" },
    { wait = [[_G.asks("Delete all at once")]], timeout = 5000, note = "asks once for the three" },
    { keys = "hh<CR>", note = "from Cancel, where the cursor is, to the first answer" },
    {
      wait = [[_G.said("3/3 to trash") and _G.all(_G.trashed)]],
      timeout = 20000,
      note = "all three are in the trash, each with its text and a record of its place",
    },
    {
      expect = [[vim.deep_equal(_G.started, { "gio" }) or error(vim.inspect(_G.started), 0)]],
      note = "gio did it, started once",
    },
    { keys = "UUU", note = "U for each" },
    {
      wait = [[_G.all(_G.back) and _G.all(_G.row)]],
      timeout = 20000,
      note = "all three are back with their text, and their rows too",
    },
    { expect = [[_G.empty()]], note = "nothing is left in the trash" },

    {
      lua = [[_G.only_trash_put(); _G.mark()]],
      note = "gio is not on the PATH any more; mark the three",
    },
    { keys = "d" },
    { wait = [[_G.asks("Delete all at once")]], timeout = 5000 },
    { keys = "hh<CR>" },
    {
      wait = [[_G.said("3/3 to trash") and _G.all(_G.trashed)]],
      timeout = 20000,
      note = "in the trash again",
    },
    {
      expect = [[vim.deep_equal(_G.started, { "trash-put" }) or error(vim.inspect(_G.started), 0)]],
      note = "by trash-put, started once",
    },
    { keys = "UUU" },
    {
      wait = [[_G.all(_G.back) and _G.all(_G.row)]],
      timeout = 20000,
      note = "U works without gio too",
    },
    { expect = [[_G.empty()]], note = "nothing is left in the trash" },
  },
}
