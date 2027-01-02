-- The built helper process on Linux in a project with a node_modules of 5000 files
-- (task filetree.nvim/abnahme-by-hand-the-helper-on-linux): TESTS/native_helper_spec.lua checks its client, here it
-- works behind the tree on screen. `:checkhealth filetree` names it; node_modules costs no inotify watch until one of
-- its folders is opened, then that one is followed; a file made in a folder that was never opened is reported, and is
-- there when the folder is opened. Killed from outside: one message, and a file made in an open folder still shows.
-- The time of a listing and of a folder's size is measured with the helper and without it, for the run's notes.
-- The program is $FILETREE_HELPER_TEST, else helper/target/release/ of this repository
-- (`cargo build --release --manifest-path helper/Cargo.toml`); without one, and on every other system, it is skipped.
return {
  id = "filetree.helper-real-linux",
  title = "filetree.nvim: the built helper process behind the own tree, with a large node_modules",
  task = "filetree.nvim/abnahme-by-hand-the-helper-on-linux",
  engine = "rpc",
  sizes = { { rows = 30, cols = 100 } },
  requires = {
    { lua = [[vim.fn.has("linux") == 1]], reason = "counts inotify watches" },
    {
      lua = [[vim.trim(vim.env.NVIM_MACHINE_ROLE or ""):lower() ~= "workstation"]],
      reason = "nothing native runs on the workstation",
    },
    {
      lua = [[vim.env.FILETREE_HELPER_TEST ~= nil or vim.api.nvim_get_runtime_file("helper/target/release/filetree-helper", false)[1] ~= nil]],
      reason = "the helper is not built: cargo build --release --manifest-path helper/Cargo.toml",
    },
  },
  steps = {
    {
      lua = [[vim.opt.shortmess:append("IAF"); vim.o.laststatus = 0; vim.o.swapfile = false; vim.g.have_nerd_font = false; vim.o.cmdheight = 3
      local work = vim.fs.normalize(vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname()))) .. "/helper_" .. vim.uv.hrtime() .. "/proj"
      _G.work = work
      _G.put = function(rel)
        vim.fn.mkdir(vim.fs.dirname(work .. "/" .. rel), "p")
        local fd = assert(io.open(work .. "/" .. rel, "wb"))
        fd:write("x")
        fd:close()
      end
      for p = 1, 250 do
        for i = 1, 20 do _G.put(("node_modules/pkg%03d/f%02d.js"):format(p, i)) end
      end
      _G.put("src/open/a.txt")
      _G.put("src/closed/deeper/b.txt")
      vim.fn.writefile({ "node_modules/" }, work .. "/.gitignore")
      vim.fn.mkdir(work .. "/.git") -- as for ripgrep, .gitignore counts in a repository only
      vim.cmd.cd(vim.fn.fnameescape(work))
      _G.notes = {}
      vim.notify = function(msg) _G.notes[#_G.notes + 1] = tostring(msg) end
      _G.helper = require("filetree.native.fs.helper")
      _G.watch = require("filetree.native.fs.watch")
      ---How many inotify watches the helper holds.
      _G.watches = function()
        local count, dir = 0, ("/proc/%d/fdinfo/"):format(_G.helper.state().pid)
        for name in vim.fs.dir(dir) do
          local fd = io.open(dir .. name, "r")
          for line in fd and fd:lines() or function() end do
            if line:find("^inotify wd:") then count = count + 1 end
          end
          if fd then fd:close() end
        end
        return count
      end]],
      timeout = 30000,
      note = "src/ with an open and a closed folder, and an ignored node_modules with 5000 files in 250 folders",
    },
    {
      lua = [[local program = vim.env.FILETREE_HELPER_TEST
        or vim.api.nvim_get_runtime_file("helper/target/release/filetree-helper", false)[1]
      require("filetree").setup({
        adapter = "native",
        native = { group_empty_dirs = false, fs = { helper = program } },
        features = {
          file_watcher = { enabled = false },
          auto_reveal = { enabled = false },
          git_status = { enabled = false },
        },
      })
      _G.adapter = require("filetree").adapter()
      _G.adapter.toggle_at("left", { dir = _G.work })
      _G.adapter.expand_node({ path = _G.work .. "/src" })
      _G.adapter.expand_node({ path = _G.work .. "/src/open" })
      _G.row = function(rel) return _G.adapter.get_node_line(_G.work .. "/" .. rel) end
      _G.reported = {}
      _G.watch.subscribe(function(dirs)
        for _, dir in ipairs(dirs) do _G.reported[dir] = true end
      end)]],
      note = "the own tree with that helper, src/ and src/open/ open",
    },
    {
      wait = "_G.row('src/open/a.txt') ~= nil and _G.watch.by_helper() and _G.helper.state().pid ~= nil and (_G.watch.state().watchers[1] or {}).helper",
      timeout = 10000,
      note = "the helper watches the project",
    },
    {
      wait = "_G.watches() == 5",
      timeout = 5000,
      note = "with a watch each for the root and the four folders of src/, none for node_modules",
    },

    { lua = [[vim.cmd("checkhealth filetree")]], timeout = 20000 },
    {
      wait = [[(function()
        local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
        return text:find("one watch of the helper process per root", 1, true) ~= nil
          and text:find("adds up folder sizes with the helper process", 1, true) ~= nil
      end)()]],
      timeout = 20000,
      note = ":checkhealth filetree names the helper and its watch",
    },
    { lua = [[vim.cmd("bwipeout!")]] },

    {
      lua = [[_G.reported = {}; _G.put("src/closed/deeper/new.txt")]],
      note = "a file in a folder that was never opened",
    },
    { wait = "_G.reported[_G.work .. '/src/closed/deeper']", timeout = 5000, note = "is reported" },
    {
      lua = [[_G.adapter.expand_node({ path = _G.work .. "/src/closed" })
      _G.adapter.expand_node({ path = _G.work .. "/src/closed/deeper" })]],
    },
    {
      wait = "_G.row('src/closed/deeper/new.txt') ~= nil",
      timeout = 5000,
      note = "and there when the folder is opened",
    },

    {
      lua = [[_G.before = _G.watches()
      _G.adapter.expand_node({ path = _G.work .. "/node_modules" })
      _G.adapter.expand_node({ path = _G.work .. "/node_modules/pkg001" })]],
      note = "open one folder of node_modules",
    },
    {
      wait = "_G.row('node_modules/pkg001/f01.js') ~= nil and _G.watches() == _G.before + 2",
      timeout = 5000,
      note = "it takes a watch, and node_modules itself; the other 249 folders none",
    },
    { lua = [[_G.put("node_modules/pkg001/new.js")]] },
    {
      wait = "_G.row('node_modules/pkg001/new.js') ~= nil",
      timeout = 5000,
      note = "a file made there shows by itself",
    },

    {
      lua = [[---ms until `start(done)` is done.
      _G.took = function(start)
        local t0, over = vim.uv.hrtime(), false
        start(function() over = true end)
        assert(vim.wait(9000, function() return over end, 1), "no answer")
        return (vim.uv.hrtime() - t0) / 1e6
      end
      local deep = require("filetree.native.fs.deep")
      _G.list = function() return _G.took(function(done) deep.files(_G.work, function() end, done, {}) end) end
      _G.size = function()
        return _G.took(function(done) require("filetree.features.ui.size_info")._query_dir_size(_G.work, done) end)
      end]],
    },
    { expect = "(require('filetree.native.fs.deep').tier()) == 'helper'" },
    { measure = "_G.list()", name = "listing with the helper", unit = "ms", runs = 5 },
    { measure = "_G.size()", name = "folder size with the helper", unit = "ms", runs = 5 },

    {
      lua = [[_G.notes = {}; vim.uv.kill(_G.helper.state().pid, "sigkill")]],
      note = "the helper is ended from outside",
    },
    { wait = "#_G.notes > 0", timeout = 5000, note = "that is said" },
    { lua = [[_G.put("src/open/after.txt")]] },
    {
      wait = "_G.row('src/open/after.txt') ~= nil",
      timeout = 5000,
      note = "a file made in an open folder still shows",
    },
    {
      expect = [[#_G.notes == 1 or error(vim.inspect(_G.notes), 0)]],
      note = "there was one message",
    },

    { lua = "_G.helper.configure(false)" },
    { expect = "(require('filetree.native.fs.deep').tier()) ~= 'helper'" },
    { measure = "_G.list()", name = "listing without the helper", unit = "ms", runs = 5 },
    { measure = "_G.size()", name = "folder size without the helper", unit = "ms", runs = 5 },
  },
}
