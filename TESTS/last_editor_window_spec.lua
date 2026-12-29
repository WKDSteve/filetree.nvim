-- TESTS/last_editor_window_spec.lua -- the tree is left as the only window and stays: `layout_guard` opens an editor
-- window beside it, and `close_on_open` took that for a file opened from the tree and closed the tree about 100 ms
-- later. Checked with both features on: netrw in the only window (`:Filetree open <dir>`), and the own tree and nvim-tree
-- after the last editor window was closed. The next file opened from the tree closes it as before.
--
--   nvim --clean --headless -u NONE -l TESTS/last_editor_window_spec.lua

-- never the Neovim folders of the person, also when started directly (TESTS/own_dirs.lua)
local own_dirs =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/own_dirs.lua")

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local root = vim.fs.dirname(here)
vim.opt.rtp:prepend(root)

---Put the first checkout that holds `probe` on the runtimepath.
---@param dirs (string|nil)[]
---@param probe string
---@return boolean
local function resolve(dirs, probe)
  for i = 1, table.maxn(dirs) do
    local dir = dirs[i]
    if dir and dir ~= "" and vim.fn.isdirectory(dir .. "/" .. probe) == 1 then
      vim.opt.rtp:prepend(dir)
      return true
    end
  end
  return false
end
local beside, lazy = vim.fs.dirname(root), own_dirs.data .. "/lazy"
resolve({ vim.env.LIB_NVIM_DIR, beside .. "/lib.nvim", lazy .. "/lib.nvim" }, "lua/lib")
resolve({ vim.env.UI_NVIM_DIR, beside .. "/ui.nvim", lazy .. "/ui.nvim" }, "lua/ui")
local has_nvimtree = resolve(
  { vim.env.FILETREE_NVIMTREE, beside .. "/nvim-tree.lua", lazy .. "/nvim-tree.lua" },
  "lua/nvim-tree"
)
vim.cmd("runtime! plugin/netrwPlugin.vim")
if vim.fn.exists(":Explore") ~= 2 then vim.cmd("silent! packadd netrw") end

local failed = 0
local function check(name, ok, detail)
  print(("  %s %s%s"):format(ok and "ok  " or "FAIL", name, ok and "" or ("  — " .. detail)))
  failed = failed + (ok and 0 or 1)
end

local tmp = vim.fs.normalize(vim.fn.tempname())
vim.fn.mkdir(tmp .. "/dir", "p")
for _, f in ipairs({ "/a.txt", "/b.txt", "/dir/c.txt" }) do
  vim.fn.writefile({ "x" }, tmp .. f)
end
vim.cmd.cd(vim.fn.fnameescape(tmp))

local filetree = require("filetree")

local function windows()
  return #vim.api.nvim_tabpage_list_wins(0)
end

---One editor window on a.txt and filetree on `adapter`, both features on.
---@param adapter string
local function start(adapter)
  vim.cmd("silent! tabonly | silent! only")
  vim.cmd("edit " .. vim.fn.fnameescape(tmp .. "/a.txt"))
  filetree.setup({
    adapter = adapter,
    deps_popup = false,
    features = { close_on_open = { enabled = true }, layout_guard = { enabled = true } },
  })
  return filetree.adapter(), vim.api.nvim_get_current_win()
end

---The tree is the only window now: an editor window comes, and the tree is still there after it.
---@param name string
---@param is_open fun(): boolean
local function stays(name, is_open)
  -- layout_guard answers after 50 ms, close_on_open in the turn after it
  vim.wait(3000, function()
    return windows() == 2 or not is_open()
  end)
  vim.wait(300, function()
    return not is_open()
  end)
  check(name .. ": the tree stays", is_open(), "it was closed again")
  check(name .. ": beside an editor window", windows() == 2, windows() .. " window(s)")
end

---Close the last editor window from the tree, then open a file from the tree.
---@param name string
---@param adapter table
---@param editor integer
local function last_window(name, adapter, editor)
  vim.wait(3000, function()
    return adapter.is_open() and adapter.get_winid() ~= nil
  end)
  local tree = adapter.get_winid()
  check(name .. ": the tree is open", tree ~= nil, "no tree window")
  if not tree then return end
  vim.api.nvim_set_current_win(tree)
  vim.api.nvim_win_close(editor, true)
  stays(name, adapter.is_open)
  if not adapter.is_open() then return end
  vim.api.nvim_set_current_win(adapter.get_winid())
  -- past the time the mark for the guard's own window lives, or it would cover this open too
  vim.wait(600, function()
    return false
  end)
  adapter.open_file(tmp .. "/b.txt", "edit")
  vim.wait(2000, function()
    return not adapter.is_open()
  end)
  check(name .. ": a file opened from it closes it", not adapter.is_open(), "it is still open")
end

-- ── netrw takes the only window ───────────────────────────────────────────────
local netrw = start("netrw")
vim.cmd("Filetree open " .. vim.fn.fnameescape(tmp .. "/dir"))
check("netrw: shows the folder", netrw.is_open(), "netrw is not open")
stays("netrw", netrw.is_open)
local shown = vim.fs.normalize(netrw.get_root_path() or "")
check("netrw: on that folder", shown:find("/dir$") ~= nil, shown)

-- ── the own tree ──────────────────────────────────────────────────────────────
local own, own_editor = start("native")
own.open_reveal(tmp .. "/a.txt")
last_window("own tree", own, own_editor)

-- ── nvim-tree ─────────────────────────────────────────────────────────────────
if has_nvimtree then
  require("nvim-tree").setup({})
  local nvimtree, editor = start("nvimtree")
  require("nvim-tree.api").tree.open()
  last_window("nvim-tree", nvimtree, editor)
else
  print(
    "n/a  nvim-tree itself: no checkout found (set FILETREE_NVIMTREE); a window like its own stands in"
  )
  filetree.setup({ adapter = "native", deps_popup = false })
  vim.cmd("silent! only")
  vim.cmd("edit " .. vim.fn.fnameescape(tmp .. "/a.txt"))
  local editor = vim.api.nvim_get_current_win()
  vim.cmd("topleft 30vsplit")
  local tree = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].filetype = "NvimTree"
  vim.api.nvim_win_set_buf(tree, buf)
  local stub = {
    name = "nvimtree",
    filetypes = { "NvimTree" },
    is_open = function()
      return vim.api.nvim_win_is_valid(tree)
    end,
    get_winid = function()
      return vim.api.nvim_win_is_valid(tree) and tree or nil
    end,
    close = function()
      vim.api.nvim_win_close(tree, true)
    end,
    open_file = function(path)
      vim.cmd("wincmd p")
      vim.cmd("edit " .. vim.fn.fnameescape(path))
    end,
  }
  -- the filetypes of the adapter in use say which buffer is a tree
  ---@diagnostic disable-next-line: duplicate-set-field
  filetree.adapter = function()
    return stub
  end
  require("filetree.features.nav.close_on_open").setup({ enabled = true }, stub)
  require("filetree.features.nav.layout_guard").setup({ enabled = true }, stub)
  last_window("nvim-tree's window", stub, editor)
end

vim.fn.delete(tmp, "rf")
os.exit(failed == 0 and 0 or 1)
