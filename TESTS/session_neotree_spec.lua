---@diagnostic disable: need-check-nil, missing-fields, undefined-field
-- session_neotree_spec.lua -- `features.org.session` brings back the open folders of a REAL neo-tree
-- (`get_expanded_paths` / `expand_paths` of adapter/neotree.lua): save, close the tree, open it with everything
-- closed, restore. Which folders are open is read from neo-tree itself, not through the adapter.
--
-- Needs neo-tree.nvim, nui.nvim and plenary.nvim at the commits CI pins (looked up like in adapter_lines.lua); without
-- them it prints an n/a line.
--
-- Usage: nvim --clean --headless -u NONE -l TESTS/session_neotree_spec.lua   (exit 1 = a check failed)

vim.opt.swapfile = false
vim.opt.shortmess:append("A")
local this = debug.getinfo(1, "S").source:sub(2)
local root_dir = vim.fn.fnamemodify(this, ":p:h:h")
vim.opt.rtp:prepend(root_dir)

local pins = dofile(root_dir .. "/TESTS/neotree_pins.lua")
---@param name string
---@param probe string
---@return boolean
local function add(name, probe)
  local places = {
    { vim.env[name:upper():gsub("[^%w]", "_") .. "_DIR"] },
    { root_dir .. "/.deps/" .. name, name },
    { vim.fn.fnamemodify(root_dir, ":h") .. "/" .. name, name },
    { vim.fn.stdpath("data") .. "/lazy/" .. name, name },
    { (vim.env.LOCALAPPDATA or "") .. "/nvim-data/lazy/" .. name, name },
    { (vim.env.HOME or "") .. "/.local/share/nvim/lazy/" .. name, name },
  }
  for _, p in pairs(places) do
    if p[1] and vim.fn.isdirectory(p[1] .. "/" .. probe) == 1 then
      if not (p[2] and pins.off_pin(p[2], vim.fs.normalize(p[1]))) then
        vim.opt.rtp:prepend(p[1])
        return true
      end
    end
  end
  return false
end
add("lib.nvim", "lua/lib")
add("ui.nvim", "lua/ui")
local has = add("plenary.nvim", "lua/plenary")
has = add("nui.nvim", "lua/nui") and has
has = add("neo-tree.nvim", "lua/neo-tree") and has
if not has then
  print("n/a  neo-tree, nui or plenary is not installed at the commit CI pins")
  return
end

local failures = 0
local function check(name, cond, detail)
  if cond then
    print("PASS  " .. name)
  else
    failures = failures + 1
    print("FAIL  " .. name .. (detail and ("  -> " .. tostring(detail)) or ""))
  end
end

local function key(p)
  local k = vim.fs.normalize(p):gsub("/+$", "")
  return vim.fn.has("win32") == 1 and k:lower() or k
end

local data_dir = vim.fn.tempname()
vim.fn.mkdir(data_dir, "p")
local real_stdpath = vim.fn.stdpath
vim.fn.stdpath = function(what)
  if what == "data" then return data_dir end
  return real_stdpath(what)
end

-- a/b/c and x/y each beside a file, so nothing is merged; g/h/i is one merged line
local work = vim.fn.tempname()
for _, d in ipairs({ "a/b/c", "x/y", "g/h/i" }) do
  vim.fn.mkdir(work .. "/" .. d, "p")
end
work = vim.fs.normalize(vim.uv.fs_realpath(work))
for _, f in ipairs({ "top.lua", "a/1", "a/b/2", "a/b/c/3", "x/4", "x/y/5", "g/h/i/6" }) do
  vim.fn.writefile({ "x" }, work .. "/" .. f)
end
vim.cmd("cd " .. vim.fn.fnameescape(work))

require("neo-tree").setup({
  close_if_last_window = false,
  enable_git_status = false,
  filesystem = {
    use_libuv_file_watcher = false,
    group_empty_dirs = true,
    follow_current_file = { enabled = true },
  },
  window = { position = "left", width = 40 },
})
local adapter = require("filetree.adapter.neotree")
local renderer = require("neo-tree.ui.renderer")
local session = require("filetree.features.org.session")
session.setup({ enabled = true, auto_save = false, auto_restore = false }, adapter)

---@return string  the open folders below the root, "a,a/b"
local function open_dirs()
  local state = adapter.get_state()
  if not state or not state.tree then return "no tree" end
  local out, base = {}, key(work)
  for _, id in ipairs(renderer.get_expanded_nodes(state.tree)) do
    local k = key(id)
    if k ~= base then out[#out + 1] = k:sub(#base + 2) end
  end
  table.sort(out)
  return table.concat(out, ",")
end

local function settle(ms)
  vim.wait(ms or 500, function()
    return false
  end, 20)
end

---@param want string
---@return boolean
local function wait_open(want)
  vim.wait(8000, function()
    return open_dirs() == want
  end, 20)
  settle()
  return open_dirs() == want
end

---@param rel string
---@return integer?
local function line_of(rel)
  return adapter.get_node_line((vim.fs.joinpath(work, rel):gsub("/", package.config:sub(1, 1))))
end

local function reopen_closed()
  adapter.collapse_all(nil)
  settle()
  adapter.close()
  settle(200)
  adapter.open_cwd()
  return wait_open("")
end

adapter.open_cwd()
check("setup: the tree opens with every folder closed", wait_open(""), open_dirs())
check("nothing open is an empty list, not nil", vim.deep_equal(adapter.get_expanded_paths(), {}))

for _, rel in ipairs({ "a", "a/b", "a/b/c", "x" }) do
  vim.wait(4000, function()
    return line_of(rel) ~= nil
  end, 20)
  local node = adapter.get_node_at_line(adapter.get_bufnr(), line_of(rel) - 1)
  adapter.expand_node(node)
end
local WANT = "a,a/b,a/b/c,x"
check("setup: the folders are open", wait_open(WANT), open_dirs())

-- a line the closed tree does not have
local cursor_line = line_of("x/4")
vim.api.nvim_win_set_cursor(adapter.get_winid(), { cursor_line, 0 })
session.save()

check("the tree starts closed again", reopen_closed(), open_dirs())
session.restore()
check("restore: the same folders are open", wait_open(WANT), open_dirs())
check(
  "restore: the cursor is on the line it was saved on",
  vim.api.nvim_win_get_cursor(adapter.get_winid())[1] == cursor_line,
  vim.inspect(vim.api.nvim_win_get_cursor(adapter.get_winid()))
)
check("restore: that line is the same file", line_of("x/4") == cursor_line)

-- `follow_current_file` closes what nobody opened when it reveals another file: these were opened
vim.cmd("wincmd l")
vim.cmd("edit " .. vim.fn.fnameescape(work .. "/top.lua"))
require("neo-tree.sources.manager").refresh("filesystem")
settle()
check("a later reveal leaves them open", open_dirs() == WANT, open_dirs())

-- the root is changed right before, as `restore` does it: neither may swallow the other
reopen_closed()
settle()
-- two roots in a row: neo-tree runs the first navigation at once and the second 100 ms later
adapter.set_root(work .. "/x")
adapter.set_root(work)
adapter.expand_paths({ work .. "/x", work .. "/x/y", work .. "/gone", work .. "/top.lua" })
check("right after set_root: root and folders both arrive", wait_open("x,x/y"), open_dirs())
check("... the root is the new one", key(adapter.get_root_path()) == key(work))

-- in addition to what is open
adapter.expand_paths({ work .. "/a" })
check("expand_paths adds to what is open", wait_open("a,x,x/y"), open_dirs())

-- a scan that was already under way draws first and uses up the list of folders to open
local fs = require("neo-tree.sources.filesystem")
local real_navigate, navigations = fs.navigate, 0
fs.navigate = function(st, ...)
  navigations = navigations + 1
  if navigations == 1 then st.force_open_folders = nil end
  return real_navigate(st, ...)
end
adapter.expand_paths({ work .. "/a/b" })
local WITH_B = "a,a/b,x,x/y"
check("a list used up by another scan is sent again", wait_open(WITH_B), open_dirs())
fs.navigate = real_navigate

local called = 0
local ok, pending = adapter.expand_paths({ work .. "/gone" }, function()
  called = called + 1
end)
settle()
check("nothing to open: on_done still runs, once", ok and pending and called == 1, called)

local raised = 0
adapter.expand_paths({ work .. "/gone" }, function()
  raised = raised + 1
  error("from on_done")
end)
settle()
check("an on_done that raises is not called again", raised == 1, raised)

-- a folder closed around an open one: only what is on screen is listed
local a_node = adapter.get_state().tree:get_node(adapter.get_expanded_paths()[1])
check("the first open folder is a", a_node ~= nil and key(a_node:get_id()) == key(work .. "/a"))
for _, id in ipairs(adapter.get_expanded_paths()) do
  if key(id) == key(work .. "/x") then adapter.get_state().tree:get_node(id):collapse() end
end
local listed = vim.tbl_map(key, adapter.get_expanded_paths())
check(
  "a folder open inside a closed one is not listed",
  vim.deep_equal(listed, { key(work .. "/a"), key(work .. "/a/b") }),
  vim.inspect(listed)
)

-- the merged line of g/h/i
reopen_closed()
adapter.expand_paths({ work .. "/g/h/i" })
check("a merged chain opens", wait_open("g/h/i"), open_dirs())
session.save()
reopen_closed()
session.restore()
check("... and comes back", wait_open("g/h/i"), open_dirs())

-- while a search is shown
local state = adapter.get_state()
state.search_pattern = "x"
state.open_folders_before_search = { state.path, "kept" }
check(
  "during a search: the folders from before it",
  vim.deep_equal(adapter.get_expanded_paths(), { "kept" }),
  vim.inspect(adapter.get_expanded_paths())
)
check("during a search: expand_paths refuses", adapter.expand_paths({ work .. "/a" }) == false)
state.search_pattern, state.open_folders_before_search = nil, nil

-- the window is closed while it waits: it stays closed
adapter.expand_paths({ work .. "/a" })
adapter.close()
settle()
check("a tree closed meanwhile is not opened again", adapter.get_winid() == nil)

vim.fn.stdpath = real_stdpath
vim.cmd("cd " .. vim.fn.fnameescape(root_dir))
vim.fn.delete(work, "rf")
print(("\nsession_neotree_spec: %d failed"):format(failures))
if failures > 0 then os.exit(1) end
