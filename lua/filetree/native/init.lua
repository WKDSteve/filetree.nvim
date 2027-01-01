---@module 'filetree.native'
---@brief The own tree: which view belongs to which tab, and opening files from it.
---@description
--- Entry point of the backend `native`. A tab has at most one view; it is created when the tree is
--- first asked for in that tab and keeps its state while its window is closed.
---
--- Key responsibilities:
--- - `current()` / `ensure()`: the view of the current tab
--- - `open_path(view, path, mode)`: open a file from the tree in an editor window, never in the tree's
--- - `setup(opts)`: the options of the `native` block of `filetree.setup()`
---
--- The adapter contract is `filetree.adapter.native`; the window is `filetree.native.view`.

local View = require("filetree.native.view")
local list = require("filetree.native.fs.list")
local service = require("filetree.native.fs.service")

local api = vim.api

local M = {}

---@class Filetree.Native.Opts
---@field position? "left"|"right"|"top"|"bottom"|"float"|"current"  Where the tree opens by default (default "left").
---@field width? integer  Width of a side tree (default 32).
---@field height? integer  Height of a tree at the top or bottom (default 15).
---@field hijack_netrw? boolean  A folder opened as a buffer (`nvim <dir>`, `:edit <dir>`) shows the tree in that window (default true).
---@field group_empty_dirs? boolean  Draw a chain of folders that hold one folder each as one line (default true).
---@field icons? boolean  File and folder icons (default true; without a Nerd Font none are drawn).
---@field max_entries? integer  Entries shown per folder; a last line says how many more there are (default 20000, 0 = no limit).
---@field watch? boolean  Follow changes on disk while the tree is shown and read only the folders that changed (default true).
---@field search_max? integer  Hits a search shows at most; a last line says how many more there are (default 1000).
---@field view_bar? boolean  Show the views as tabs in the winbar of the tree window, clickable (default true; with one view there is no bar).
---@field row_icon_color? boolean  The icon of a row takes the color its source gave the row, a red test its red sign (default true); false: a sign in the normal text color, a file type in its own.
---@field name_float? boolean  A name too long for the window is drawn cut; while the cursor is on such a line, show the full name in a small float next to it (default true).
---@field ai? Filetree.Ai.Opts  Words to tree actions through ai.nvim: `:Filetree ask <text>` and a microphone in the view bar (default off: `enabled = false`).
---@field width_key? string|false  The key that cycles the width of a side tree through three steps (default "e"; false: no key, `:Filetree action cycle_width` stays).
---@field expand_all_max? integer  Folders "expand all" (`E`) opens at most; it says how many it left closed (default 200).
---@field sticky_parents? integer|false  While the tree is scrolled, the folders the top row lies in stay pinned on top: at most this many, the nearest ones (default 3; 0 or false: none).
---@field fs? { helper?: "auto"|false|string }  The helper process (`filetree.native.fs.helper`): `"auto"` (default) uses `stdpath("data")/filetree-helper/filetree-helper` when it is there; `false` never; a path uses that program. On a machine with `NVIM_MACHINE_ROLE=workstation` none is used, a path neither.
---@field sparse_checkout? Filetree.Sparse.Opts  What a sparse checkout leaves out: shown dimmed, `<CR>` shows a file as it is in HEAD, `gc` checks a folder out after a question (default on; `{ enabled = false }`: not shown).
---@field views? (string|Filetree.Native.ViewSpec)[]  The views of the tree, in the order of the view bar: `{ "files" }` is one view with one source, `{ name = "work", "buffers", "git" }` one view with two sections (default: the files, then one view per registered source).

---One entry of `native.views`: the sources of the view as list items, and its name.
---@class Filetree.Native.ViewSpec
---@field name? string  Default: the first source.
---@field title? string  The tab of the view in the bar. Default: the title of its one source, else its name.
---@field icon? string  The glyph of the tab (a Nerd Font one). Default: the icon of its one source.
---@field [integer] string  A source name.

---@type Filetree.Native.Opts
local DEFAULTS = {
  position = "left",
  width = 32,
  height = 15,
  hijack_netrw = true,
  group_empty_dirs = true,
  icons = true,
  max_entries = 20000,
  watch = true,
  search_max = 1000,
  view_bar = true,
  name_float = true,
  row_icon_color = true,
  expand_all_max = 200,
  width_key = "e",
  sticky_parents = 3,
}

---@type Filetree.Native.Opts
local options = vim.deepcopy(DEFAULTS)

---@type table<integer, Filetree.View>  tabpage -> view
local views = {}

---@param opts? Filetree.Native.Opts
function M.setup(opts)
  options = vim.tbl_extend("force", vim.deepcopy(DEFAULTS), opts or {})
  require("filetree.native.source").register()
  require("filetree.native.explorer").register()
  require("filetree.native.ai").setup(options.ai)
  require("filetree.native.sparse").setup(options.sparse_checkout)
  M.hijack_netrw(options.hijack_netrw ~= false)
end

---Show a folder that is opened as a buffer as the tree, in the same window, the way netrw would.
---@param buf integer
---@return boolean shown
function M.show_dir_buffer(buf)
  if not api.nvim_buf_is_valid(buf) then return false end
  -- Neovim 0.13 lists a folder itself (`nvim.dir`, a `nofile` buffer marked `b:nvim_dir`) before this runs
  if vim.bo[buf].buftype ~= "" and vim.b[buf].nvim_dir == nil then return false end
  local name = api.nvim_buf_get_name(buf)
  if name == "" or vim.fn.isdirectory(name) == 0 then return false end
  local win = vim.fn.bufwinid(buf)
  if win == -1 then return false end
  local dir = list.norm(vim.fn.fnamemodify(name, ":p"))
  api.nvim_set_current_win(win)
  local view = M.ensure(dir)
  if view.root ~= dir then
    if view:is_open() then view:close() end
    view:set_root(dir)
  end
  view:open("current")
  -- the folder buffer was only the way in; it is nothing to go back to
  if api.nvim_buf_is_valid(buf) and vim.fn.bufwinid(buf) == -1 then
    pcall(api.nvim_buf_delete, buf, { force = true })
  end
  if view._prev_buf == buf then view._prev_buf = nil end
  return true
end

---Turn the netrw replacement on or off. With it on, netrw's own folder listing is not used: its
---autocommands are taken out when it is loaded (they would draw over the tree first).
---@param on boolean
function M.hijack_netrw(on)
  local group = api.nvim_create_augroup("filetree_native_netrw", { clear = true })
  if not on then return end
  pcall(api.nvim_clear_autocmds, { group = "FileExplorer" })
  api.nvim_create_autocmd("BufEnter", {
    group = group,
    nested = true,
    desc = "[filetree] A folder opened as a buffer shows the own tree",
    callback = function(ev)
      if require("filetree.adapter").get() == nil then return end
      if require("filetree.adapter").get().name ~= "native" then return end
      vim.schedule(function()
        M.show_dir_buffer(ev.buf)
      end)
    end,
  })
  -- `nvim <dir>` with filetree set up later (a lazy-loading plugin manager): that BufEnter is over,
  -- the folder buffer is already on screen
  vim.schedule(function()
    local adapter = require("filetree.adapter").get()
    if adapter and adapter.name == "native" then M.show_dir_buffer(api.nvim_get_current_buf()) end
  end)
end

---@return Filetree.Native.Opts
function M.options()
  return options
end

---Draw the directory tree of a folder into a buffer another plugin owns (its own float): the layout
---`embed`. No keys, no autocmds, no view bar; a handle with `move`, `select`, `expand`, `collapse`,
---`toggle`, `current`, `rows`, `refresh` and `close` (`filetree.native.embed`). Works without
---`setup()` and whatever backend is active.
---@param target integer|{ buf?: integer, win?: integer, root?: string }  A buffer, or a table that names the buffer or a window showing it (and may carry `root` and the options).
---@param root? string  A directory.
---@param opts? Filetree.Embed.Opts
---@return Filetree.Embed|nil handle
---@return string|nil err
function M.embed(target, root, opts)
  local buf = target
  if type(target) == "table" then
    opts = vim.tbl_extend("keep", opts or {}, target)
    root = root or target.root
    buf = target.buf
    if buf == nil and type(target.win) == "number" and api.nvim_win_is_valid(target.win) then
      buf = api.nvim_win_get_buf(target.win)
    end
  end
  ---@cast buf integer
  return require("filetree.native.embed").open(buf, root or "", opts)
end

---The state of the file layer of the own tree: the watcher handles and their folders, what is held
---back, what is being read. Plain data, a copy; reading it starts nothing (no handle, no view).
---@return Filetree.FsState
function M.fs_state()
  local adapter = require("filetree.adapter").get()
  ---@type Filetree.FsState
  local state = require("filetree.native.fs.watch").state()
  state.active = adapter ~= nil and adapter.name == "native"
  state.watch = options.watch ~= false
  state.reading = service.reading()
  state.folders = service.states()
  state.roots = M.roots()
  return state
end

---The views of the tree, in the order of the view bar. With `native.views` set, exactly those; without,
---the files and one view per registered source, in registration order.
---@return Filetree.View.Spec[]
function M.views()
  local out, seen = {}, {}
  ---@param name any
  ---@param sources string[]
  ---@param spec? table  The entry of `native.views` it comes from: its own title and icon.
  local function add(name, sources, spec)
    if type(name) ~= "string" or name == "" or seen[name] or #sources == 0 then return end
    seen[name] = true
    local title = spec and type(spec.title) == "string" and spec.title ~= "" and spec.title or nil
    local icon = spec and type(spec.icon) == "string" and spec.icon ~= "" and spec.icon or nil
    out[#out + 1] = { name = name, sources = sources, title = title, icon = icon }
  end
  if type(options.views) == "table" and #options.views > 0 then
    for _, spec in ipairs(options.views) do
      local sources = {}
      for _, source in ipairs(type(spec) == "table" and spec or { spec }) do
        if type(source) == "string" and source ~= "" then sources[#sources + 1] = source end
      end
      add(
        type(spec) == "table" and spec.name or sources[1],
        sources,
        type(spec) == "table" and spec or nil
      )
    end
  else
    add("files", { "files" })
    local registry = require("filetree.registry")
    -- the tree's own sources first, in their fixed order: when a plugin registered must not decide
    -- where the buffers stand in the bar
    for _, name in ipairs(require("filetree.native.source").NAMES) do
      local ok, entry = pcall(registry.get, "source", name)
      if ok and entry then add(name, { name }) end
    end
    local ok, registered = pcall(registry.list, "source")
    for _, entry in ipairs(ok and registered or {}) do
      add(entry.name, { entry.name })
    end
  end
  if #out == 0 then add("files", { "files" }) end
  return out
end

---The test for the names the ignore list hides, as it stands now.
---@return fun(name: string, path: string): boolean
local function ignored()
  return require("filetree.util.ignore").predicate()
end

---The view of the current tab, or nil when the tree was never asked for in it.
---@return Filetree.View|nil
function M.current()
  -- tabs that are gone give their view back: before the answer, so that a tree in the tab one is
  -- in does not keep the views (and the roots) of closed tabs alive
  local gave_up = false
  for known, gone in pairs(views) do
    if not api.nvim_tabpage_is_valid(known) then
      views[known] = nil
      gone:dispose()
      gave_up = true
    end
  end
  if gave_up then M.roots_changed() end
  return views[api.nvim_get_current_tabpage()]
end

---The roots of the trees there are (one per tab that asked for one), sorted, each once.
---@return string[]
function M.roots()
  local out, seen = {}, {}
  for _, view in pairs(views) do
    if view.root and not seen[view.root] then
      seen[view.root] = true
      out[#out + 1] = view.root
    end
  end
  table.sort(out)
  return out
end

---@type string  The roots that were announced last, as one string.
local announced = ""

---Say which roots the trees show, when that changed: `User FiletreeRoots` with `data.roots`. Called
---wherever a tree is made, rooted elsewhere or given up. A plugin that scans in the background (which
---images are orphans, which recordings have a transcript) scans what the tree shows, not the working
---directory; nothing is fired while the roots are the ones announced before.
function M.roots_changed()
  local roots = M.roots()
  local key = table.concat(roots, "\n")
  if key == announced then return end
  announced = key
  pcall(api.nvim_exec_autocmds, "User", {
    pattern = "FiletreeRoots",
    modeline = false,
    data = { roots = roots },
  })
end

---The view of the current tab; created at `root` (default: the working directory) when there is none.
---@param root? string
---@return Filetree.View
function M.ensure(root)
  local view = M.current()
  if view then return view end
  view = View.new({
    root = root or vim.fn.getcwd(),
    position = options.position,
    width = options.width,
    height = options.height,
    group_empty = options.group_empty_dirs,
    icons = options.icons,
    max_entries = options.max_entries,
    watch = options.watch,
    search_max = options.search_max,
    hide = ignored,
    views = M.views,
    view_bar = options.view_bar,
    name_float = options.name_float,
    row_icon_color = options.row_icon_color,
    expand_all_max = options.expand_all_max,
    sticky_parents = options.sticky_parents,
  })
  views[api.nvim_get_current_tabpage()] = view
  M.roots_changed()
  return view
end

---The view that draws `buf`, in whichever tab.
---@param buf integer
---@return Filetree.View|nil
function M.of_buf(buf)
  return View.of_buf(buf)
end

---Every view there is.
---@return Filetree.View[]
function M.all()
  return vim.tbl_values(views)
end

---Forget every view and close its window and buffer. For tests and for a change of backend.
function M.reset()
  for _, view in pairs(views) do
    pcall(view.close, view)
    pcall(view.dispose, view)
  end
  views = {}
  M.roots_changed()
  service.invalidate()
  require("filetree.native.fs.watch").stop_all()
  require("filetree.native.decor").stop()
  require("filetree.native.sparse").reset()
  require("filetree.native.action").reset()
  require("filetree.native.source").unregister()
  require("filetree.native.explorer").unregister()
  require("filetree.native.ai").reset()
end

---A window a file can be opened in: not the tree, not a float, not a special buffer.
---@param view Filetree.View
---@return integer|nil
local function editor_window(view)
  ---@param win integer
  local function usable(win)
    if not api.nvim_win_is_valid(win) or win == view.win then return false end
    if api.nvim_win_get_config(win).relative ~= "" then return false end
    local buf = api.nvim_win_get_buf(win)
    -- a file shown from HEAD (sparse checkout) is a special buffer in an ordinary editor window
    local special = vim.bo[buf].buftype ~= "" and not vim.b[buf].filetree_hidden
    return not special and View.of_buf(buf) == nil
  end
  local previous = vim.fn.win_getid(vim.fn.winnr("#"))
  if previous ~= 0 and usable(previous) then return previous end
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if usable(win) then return win end
  end
  return nil
end

---@type table<string, string>
local COMMANDS = { edit = "edit", split = "split", vsplit = "vsplit", tab = "tabedit" }
---@type table<string, string>  The same modes for a buffer that is no file (a terminal).
local BUFFER_COMMANDS =
  { edit = "buffer", split = "sbuffer", vsplit = "vertical sbuffer", tab = "tab sbuffer" }

---@param path string
---@return fun(mode: FiletreeOpenMode, keepalt?: boolean)
local function file_shower(path)
  return function(mode, keepalt)
    require("filetree.util.open_literal").open(
      path,
      { cmd = COMMANDS[mode] or COMMANDS.edit, mods = { keepalt = keepalt == true } }
    )
  end
end

---@param bufnr integer
---@return fun(mode: FiletreeOpenMode, keepalt?: boolean)
local function buffer_shower(bufnr)
  return function(mode, keepalt)
    local command = BUFFER_COMMANDS[mode] or BUFFER_COMMANDS.edit
    vim.cmd((keepalt and "keepalt " or "") .. command .. " " .. bufnr)
  end
end

---Show a file or a buffer from the tree in an editor window.
---@param view Filetree.View
---@param show fun(mode: FiletreeOpenMode, keepalt?: boolean)  Shows the target from the current window.
---@param mode FiletreeOpenMode
---@param win? integer
---@return boolean ok
---@return integer|nil shown_in  The window the target is in now.
local function open_in_editor(view, show, mode, win)
  if mode == "tab" then
    local ok = pcall(show, mode)
    return ok, ok and api.nvim_get_current_win() or nil
  end

  if view.position == "current" and view:is_open() then
    -- the tree sits in an editor window: the file takes its place
    local tree_win = view.win
    view.win = nil
    local ok = pcall(show, mode)
    -- a split leaves the tree where it is (and so does a file that could not be opened): without its
    -- window the view would not follow the cursor any more and answer with the row of before
    if
      tree_win
      and api.nvim_win_is_valid(tree_win)
      and api.nvim_win_get_buf(tree_win) == view.buf
    then
      view.win = tree_win
    end
    return ok, ok and api.nvim_get_current_win() or nil
  end

  -- a floating tree is in the way of the file it opens
  if view.position == "float" and view:is_open() then view:close() end
  local target = (win and api.nvim_win_is_valid(win) and win ~= view.win) and win
    or editor_window(view)
  if not target then
    local adapter = require("filetree.adapter").get()
    target = require("filetree.util.window").open_editor_window(adapter, { empty = true })
  end
  if not target then return false, nil end

  if mode == "preview" then
    -- shown in the editor window, the focus stays in the tree
    local ok = pcall(api.nvim_win_call, target, function()
      show("edit", true)
    end)
    return ok, ok and target or nil
  end
  -- Leave the tree window first and open the file from the editor window, the order a user's own
  -- `<C-w>l :edit` has: whoever watches for "a file was opened from the tree" (close_on_open) sees
  -- WinLeave of the tree before BufWinEnter of the file.
  api.nvim_set_current_win(target)
  if not pcall(show, mode) then return false, nil end
  return true, api.nvim_get_current_win()
end

---Open a file from the tree.
---@param view Filetree.View
---@param path string
---@param mode? FiletreeOpenMode
---@param win? integer  Open it in this window (a window picker's answer) instead of choosing one.
---@return boolean
function M.open_path(view, path, mode, win)
  return (open_in_editor(view, file_shower(path), mode or "edit", win))
end

---Open what a node stands for: its buffer (`data.bufnr`) or its file (`path`), at `data.lnum` /
---`data.col` when the source gave a place. A node with neither is nothing to open.
---@param view Filetree.View
---@param node Filetree.Node
---@param mode? FiletreeOpenMode
---@param win? integer
---@return boolean
function M.open_node(view, node, mode, win)
  local data = type(node.data) == "table" and node.data or {}
  local ok, shown_in = false, nil
  local bufnr = data.bufnr
  if type(bufnr) == "number" and api.nvim_buf_is_valid(bufnr) then
    -- by number: a terminal has no file name, and a file open in a buffer is that buffer
    ok, shown_in = open_in_editor(view, buffer_shower(bufnr), mode or "edit", win)
  elseif type(node.path) == "string" then
    ok, shown_in = open_in_editor(view, file_shower(node.path), mode or "edit", win)
  end
  if ok and shown_in and type(data.lnum) == "number" then
    local last = api.nvim_buf_line_count(api.nvim_win_get_buf(shown_in))
    local lnum = math.max(1, math.min(data.lnum, last))
    pcall(api.nvim_win_set_cursor, shown_in, { lnum, math.max(0, tonumber(data.col) or 0) })
  end
  return ok
end

return M
