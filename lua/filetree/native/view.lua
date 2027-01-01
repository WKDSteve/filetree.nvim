---@module 'filetree.native.view'
---@brief One tree window of the own tree: its model, its buffer, its cursor.
---@description
--- A view owns a `lib.nvim.tree` instance over the `files` source, the buffer its rows are written to
--- and the window that shows it. What is open, where the cursor is and how the listing is sorted
--- belong to the view and survive closing the window; what is on disk comes from the shared directory
--- cache (`filetree.native.fs.list`).
---
--- Key responsibilities:
--- - Apply the tree's splices to the buffer: one `nvim_buf_set_lines` per changed range
--- - Keep the cursor on its node (by id) when lines above it come and go
--- - Draw highlights for the visible lines only (decoration provider, ephemeral extmarks)
--- - Open, close and place the window: `left`, `right`, `float`, `current`
---
--- The buffer text is indent, expander, icon and name (`filetree.native.render.line`). Features
--- reach a view through `filetree.adapter.native`, not through this module.

local tree_core = require("lib.nvim.tree")
local list = require("filetree.native.fs.list")
local service = require("filetree.native.fs.service")
local files = require("filetree.native.source.files")
local watch = require("filetree.native.fs.watch")
local render = require("filetree.native.render.line")
local columns = require("filetree.native.render.columns")
local decor = require("filetree.native.decor")
local pane_mod = require("filetree.native.pane")
local bar = require("filetree.native.bar")
local sticky = require("filetree.native.sticky")
local sparse = require("filetree.native.sparse")
local window = require("filetree.util.window")

local api = vim.api

local M = {}

M.FILETYPE = "filetree"

local NS = api.nvim_create_namespace("filetree_native")
local AUGROUP = api.nvim_create_augroup("filetree_native_view", { clear = true })

--- Tree highlight group -> the editor group it links to by default; "" is a group without colours of its
--- own. `FiletreeName` is one: a link to `Normal` brings its background along, and on Neovim 0.11 that
--- covers the cursor line behind the name.
---@type table<string, string>
M.HL = {
  FiletreeDirectory = "Directory",
  FiletreeName = "",
  FiletreeIndent = "NonText",
  FiletreeExpander = "NonText",
  FiletreeRoot = "Title",
  FiletreeFolderIcon = "Directory",
  FiletreeMore = "Comment",
  FiletreeHidden = "NonText",
  FiletreeHiddenIcon = "NonText",
  FiletreeOpened = "Special",
  FiletreeModified = "DiagnosticWarn",
  FiletreeNameFloat = "NormalFloat",
  FiletreeSticky = "NormalFloat",
  FiletreeEmbedSelection = "CursorLine",
}

--- Node kinds that are a line of text and no entry: no icon, no badge, drawn like a comment.
---@type table<string, true>
local QUIET = { more = true, unavailable = true, note = true }

--- Entries from which a folder that is read again is taken over in slices (one tick each for the
--- read, for sorting and nodes, for the merge and the lines). Below it the whole answer costs a few
--- milliseconds and a tick more would only delay it.
local SLICE_FROM = 1000

--- Roots a tree remembers for the way back.
local ROOT_HISTORY = 50

---@type table<integer, Filetree.View>  buffer -> view
local by_buf = {}
---@type table<string, string>  icon name -> highlight group, created once
local icon_groups = {}
---@type (fun(bufnr: integer?))[]
local render_listeners = {}
---@type fun()  Defined with the drawing code below.
local redraw_views
---@type table<integer, integer>  window -> columns its text may use, read once per redraw
local text_width = {}
---@type table<integer, integer>  window -> columns it is scrolled sideways, read once per redraw
local left_col = {}

---@class Filetree.View
---@field root string  Normalized root directory.
---@field buf integer?
---@field win integer?
---@field position FiletreeTreePosition
---@field tree Lib.Tree
---@field sort { kind: FiletreeSortKind, descending: boolean }
---@field hide_ignored boolean
---@field cursor_id string?
---@field root_error string?  Why the root could not be read, when it could not.
---@field view_name string  The view on screen: "files", or the name of a view of registered sources.
---@field private _panes table<string, Filetree.Pane>  The trees of the other views, by view name.
---@field package _pane Filetree.Pane?  The one on screen; nil while the files are shown.
---@field private _file_sections table<string, Filetree.FilesSection>  The files as a section of a view of sections, by view name.
---@field private _files_cursor any  Where the cursor of the files was when another view took over.
---@field private _deferred (fun())[]  Changes of the file listing asked for while another view was shown.
---@field private _relist_pending boolean?  One of them is "build the listing again".
---@field actions Filetree.Action.Table?  Every key of the buffer (`filetree.native.action`).
---@field _feature_maps table<string, table>?  The feature mappings the action table took over, by lhs.
---@field _running table<string, table<string, true>>?  Per key, the actions running on it right now.
---@field _foreign table<string, true>?  Keys the user or another plugin mapped on the buffer: the table leaves them alone.
---@field width integer
---@field height integer  Of a tree at the top or bottom.
---@field _alone_size integer?  The width (height) a docked tree had before it became the only window of its tab.
---@field _ask_again boolean?  The sources of the view are about to be asked again after a file operation.
---@field _name_win integer?  The float that shows the full name of the cursor line while it is drawn cut.
---@field _root_back string[]  The roots shown before this one, the last one last.
---@field _open_wanted table<string, (string|number)[]>  Per view of sources not shown yet: the nodes to have open when it is.
---@field _root_forward string[]  The roots gone back from, for the way forward again.
---@field _name_shown { name: string, lnum: integer, col: integer }?  What that float says, and where.
---@field _sync boolean
---@field private _loaded table<string, true>  Folder ids whose children were read.
---@field private _hidden_open table<string, string>  Hidden folders that were opened: id -> path.
---@field _has_hidden boolean?  It shows, or showed, something a sparse checkout leaves out.
---@field package _unsubscribe_sparse fun()?
---@field private _alias table<string, string>  A folder inside a merged line -> the id of that line.
---@field private _chains table<string, string[]>  Listed folder -> the folders its listing put into `_alias`.
---@field _kept table<string, true>  Paths shown although their folder is cut at `max_entries` before them (they were revealed).
---@field private _kept_in table<string, string>  Folder -> the one path of `_kept` in it.
---@field _prev_buf integer?  The buffer a `current` view replaced.
---@field private _watches table<string, fun()>  Watched folder -> give the reference back.
---@field private _unsubscribe_watch fun()?
---@field private _reading table<string, boolean>  Folder ids being read again: true = read once more after this one.
---@field private _generation integer  Counts the trees this view has built.
---@field main Lib.Tree  The tree of the files; `tree` is what is on screen (the same, or the hits of a search).
---@field private _known table<string, true>  Every path the view has made a node of.
---@field private _known_dirs table<string, true>
---@field private _search Filetree.View.Search?
---@field private _search_gen integer?
---@field private _main_cursor string?  Where the cursor of the main tree was when the search began.
---@field private _seen_closed boolean?  The window was closed at least once.
---@field _opts Filetree.View.Opts
---@field private _loader_fn fun(node: Filetree.Node, cb: fun(list?: Filetree.Node[], err?: string))
local View = {}
View.__index = View

---@class Filetree.View.Search
---@field query string
---@field hits string[]  The hits that are shown, `max` at most.
---@field total integer  Every hit, shown or not.
---@field dirs table<string, true>
---@field known table<string, true>  The hits from what the view had read; the listing does not count them twice.
---@field max integer
---@field done boolean
---@field pending boolean
---@field cancel? fun()

---@class Filetree.View.Opts
---@field root string
---@field position? FiletreeTreePosition
---@field width? integer
---@field height? integer  Height of a tree at the top or bottom.
---@field group_empty? boolean
---@field hide? fun(): fun(name: string, path: string): boolean  Answers the test for the names `hide_ignored` hides; asked once per listing.
---@field icons? boolean  false: no icons at all.
---@field max_entries? integer  Entries shown per folder (see `Filetree.Files.Opts`).
---@field watch? boolean  Follow changes on disk while the tree is shown (default true).
---@field search_max? integer  Hits a search shows at most (default 1000).
---@field search_tier? "fd"|"rg"|"lua"  Force how a search lists files (specs).
---@field views? fun(): Filetree.View.Spec[]  The views there are, in the order of the view bar (default: the files only).
---@field view_bar? boolean  Show the views as tabs in the winbar of the tree window (default true).
---@field row_icon_color? boolean  The icon of a row takes the color its source gave the row (default true).
---@field name_float? boolean  Show the full name next to the cursor line while that name is drawn cut (default true).
---@field expand_all_max? integer  Folders "expand all" opens at most (default 200).
---@field sticky_parents? integer|false  Folders pinned on top while the tree is scrolled, at most (default 0: none).

---One view: a name and the sources it shows, one section each.
---@class Filetree.View.Spec
---@field name string
---@field sources string[]
---@field title? string  Set in `native.views`; else the bar takes the title of the source.
---@field icon? string  Set in `native.views`; else the bar takes the icon of the source.

local function define_highlights()
  for group, link in pairs(M.HL) do
    api.nvim_set_hl(0, group, { link = link ~= "" and link or nil, default = true })
  end
end

---Define the groups of `M.HL` (links, `default`): for a reader of the groups that draws without a
---tree window (`filetree.native.embed`). The tree window does it when it opens and on `ColorScheme`.
M.define_highlights = define_highlights

---@param row Lib.Tree.Row
---@return string|nil glyph
---@return string|nil hl
local function icon_of(row)
  local node = row.node
  if QUIET[node.kind] then return nil, nil end
  -- a source's own glyph for the node wins over what the name would get
  if type(node.icon) == "string" and node.icon ~= "" then return node.icon, nil end
  local nerd = require("lib.nvim.ui.nerd_font").available()
  if node.kind == "hidden" then
    return sparse.options().icon or (nerd and "" or "◌"), "FiletreeHiddenIcon"
  end
  -- a file that has children (a file and its diagnostics) is drawn as the file it is
  if (row.expandable and node.kind ~= "file") or node.kind == "dir" then
    -- a group of a source (no path) is no folder: its expander says enough
    if not nerd or not (node.kind == "dir" or node.path) then return nil, nil end
    return row.expanded and "" or "", "FiletreeFolderIcon"
  end
  -- a leaf that is no file (a symbol, a terminal) has no file type to draw
  if not node.path then return nil, nil end
  local icons = require("lib.nvim.ui.icons")
  local glyph, color, name = icons.get(row.node.label, nil, { fallback = "" })
  if not glyph or glyph == "" then return nil, nil end
  local key = name or "Default"
  local group = icon_groups[key]
  if not group then
    -- once per icon name: defining a group forces a full redraw, so never while drawing a line twice
    group = icons.hl_group(key, color)
    icon_groups[key] = group
  end
  return glyph, group
end

---The icon of a row in the color its source gave the row (`node.hl`): a red row has a red sign. A file
---or a folder keeps the color of its type unless the source chose the glyph itself.
---@param row Lib.Tree.Row
---@return string|nil glyph
---@return string|nil hl
local function row_colored_icon(row)
  local glyph, group = icon_of(row)
  local node = row.node
  if glyph and type(node.hl) == "string" and node.hl ~= "" and node.kind ~= "hidden" then
    local own = type(node.icon) == "string" and node.icon ~= ""
    if own or (node.kind ~= "file" and node.kind ~= "dir") then return glyph, node.hl end
  end
  return glyph, group
end

---@param self Filetree.View
---@return Filetree.LineOpts
local function line_opts(self)
  local icon = self._opts.row_icon_color ~= false and row_colored_icon or icon_of
  return {
    icon = self._opts.icons ~= false and icon or nil,
    trailing_slash = true,
  }
end

--- The text of a line of the files, as it was rendered last, and what of the row it was rendered from
--- (depth, open or closed, expander, icons, as one number). A folder that is read again reports all
--- its rows as changed, and rendering a line costs many times what looking one up does: a row that
--- still looks the same hands its text back. Only for the entries of the disk in the tree of the
--- files: such a node never changes in place (another name is another path and so another node),
--- which a node of a source may, and the line that counts the rest of a cut folder does. Keyed by the node table (the tree keeps it across a re-read), weak: a node that left the
--- tree takes its text with it. Two flat tables, no table per row: ten thousand of those made the
--- first open of a large folder a fifth slower.
---@type table<table, string>
local text_of = setmetatable({}, { __mode = "k" })
---@type table<table, integer>
local state_of = setmetatable({}, { __mode = "k" })

---Forget every remembered line: something a line depends on changed that no row says (the icon font).
function M.forget_lines()
  text_of = setmetatable({}, { __mode = "k" })
  state_of = setmetatable({}, { __mode = "k" })
end

---@param self Filetree.View
---@param row Lib.Tree.Row
---@return Filetree.Line
local function line_of_row(self, row)
  local line = render.render(row, line_opts(self))
  local kind = row.node.kind
  -- the head of a section stands where the root of the files stands
  local head = row.id == self.root or (self._pane ~= nil and row.depth == 0)
  local whole = (QUIET[kind] and "FiletreeMore")
    or (kind == "hidden" and "FiletreeHidden")
    or (head and "FiletreeRoot")
    -- the color a source gave the name of its node (the severity of a diagnostic)
    or (type(row.node.hl) == "string" and row.node.hl)
    or nil
  if whole then
    for _, span in ipairs(line.spans) do
      if span.col_start >= line.name_start then span.hl = whole end
    end
  end
  return line
end

-- ── model ──────────────────────────────────────────────────────────────────────

---@return fun(name: string, path: string): boolean
function View:_hide()
  if not self.hide_ignored or not self._opts.hide then
    return function()
      return false
    end
  end
  -- asked once per listing, not once per entry: the factory may be costly (it resolves a feature)
  return self._opts.hide()
end

---The lazy `children` of every folder node of this view.
---@private
---@return fun(node: Filetree.Node, cb: fun(list?: Filetree.Node[], err?: string))
function View:_loader()
  local loader
  loader = function(node, cb)
    local dir = node.path
    local function done(entries, err)
      if not entries then
        cb(nil, err)
        return
      end
      self._loaded[node.id] = true
      self:_watch_dir(dir)
      cb(self:_nodes(dir, entries, loader))
    end
    -- The cache may hold this folder from a look into it (merging `a/b/c` reads ahead). Without a
    -- watcher on it nobody would have said that it changed since: read it now.
    if not watch.covers(dir) then service.invalidate(dir) end
    if self._sync then
      done(service.list_sync(dir))
    else
      service.list(dir, done)
    end
  end
  return loader
end

---@private
---@param dir string
---@param entries Filetree.Fs.Entry[]
---@param loader function
---@return Filetree.Node[]
function View:_nodes(dir, entries, loader)
  local hidden = sparse.entries(dir, entries)
  if #hidden > 0 then
    entries = vim.list_extend(hidden, entries)
    self:_shows_hidden()
  end
  local nodes = files.nodes(entries, {
    hidden_in = function(folder)
      return sparse.partly(folder) ~= nil
    end,
    hidden_loader = function(node, cb)
      self._hidden_open[node.id] = node.data.dir
      cb(self:_nodes(node.data.dir, {}, loader))
    end,
    dir = dir,
    max_entries = self._opts.max_entries,
    keep = self._kept,
    loader = loader,
    sort = self.sort,
    rank = self:_sort_rank(),
    hide = self:_hide(),
    group_empty = self._opts.group_empty,
  })
  -- what this folder's listing merged last time is not merged any more unless it says so again: a
  -- line `a/b` that split leaves `a` its own id (the old line `a/b` is still a node, below `a`)
  for _, member in ipairs(self._chains[dir] or {}) do
    self._alias[member] = nil
  end
  local members = {}
  self._chains[dir] = members
  for _, node in ipairs(nodes) do
    if node.path then
      self._known[node.path] = true
      if node.kind == "dir" then self._known_dirs[node.path] = true end
    end
    local chain = node.data and node.data.chain
    if chain then
      for i = 1, #chain - 1 do
        self._alias[chain[i]] = node.id
        members[#members + 1] = chain[i]
      end
      -- Every folder of the line decides what the line is; none of them is loaded. Named to the
      -- watcher on every system: where a watch on the root covers them that is one more reference
      -- to it, and a watcher that leaves folders out (the helper process skips ignored ones)
      -- learns which of them the tree shows.
      for _, member in ipairs(chain) do
        self:_watch_dir(member)
      end
    end
  end
  return nodes
end

---The tree has an entry a sparse checkout leaves out: from now on every key asks first whether it does
---something with the node under the cursor (`filetree.native.action`).
---@private
function View:_shows_hidden()
  if self._has_hidden then return end
  self._has_hidden = true
  vim.schedule(function()
    if self.actions and self.buf and api.nvim_buf_is_valid(self.buf) then
      require("filetree.native.action").sync(self)
    end
  end)
end

---What is hidden in the work tree `top` is something else now: list the folders of it again.
---@package
---@param top string
function View:_hidden_changed(top)
  for id in pairs(self._loaded) do
    local node = self.main:node(id)
    if node and node.path and (list.inside(top, node.path) or list.inside(node.path, top)) then
      self:refresh_dir(id)
    end
  end
  self:sync_cursor()
  -- the open hidden folders, the outer ones first: listing one may take the next one out
  local open = vim.tbl_keys(self._hidden_open)
  table.sort(open, function(a, b)
    return #a < #b
  end)
  for _, id in ipairs(open) do
    if self.main:node(id) then
      local nodes = self:_nodes(self._hidden_open[id], {}, self._loader_fn)
      self:_apply_main(self.main:merge_children(id, nodes))
    else
      self._hidden_open[id] = nil
    end
  end
end

---Run `fn` with folders read synchronously, so that what it expands is there when it returns.
---@private
---@param fn fun()
function View:_now(fn)
  local was = self._sync
  self._sync = true
  local ok, err = pcall(fn)
  self._sync = was
  if not ok then error(err, 0) end
end

---@package
function View:_build()
  self:_drop_search()
  self._loaded, self._alias, self._reading = {}, {}, {}
  self._chains, self._hidden_open = {}, {}
  self._known, self._known_dirs = {}, {}
  self._generation = (self._generation or 0) + 1
  -- the handles belong to the folders of the old tree; a view that was following keeps following
  local following = self._unsubscribe_watch ~= nil
  self:_unwatch()
  local root = self.root
  self._loader_fn = self:_loader()
  -- The root is read here and handed over as a list: the tree core counts a root as open from the
  -- start, so it never asks a lazy root for its children.
  local entries, err = service.list_sync(root)
  local built
  self.root_error = entries == nil and err or nil
  self._loaded[root] = true
  built = tree_core.new({
    root = {
      id = root,
      label = root == "/" and "" or list.basename(root),
      kind = "dir",
      path = root,
      children = self:_nodes(root, entries or {}, self._loader_fn),
    },
    on_change = function(changes)
      -- an answer for a tree this view no longer shows (the root changed while a folder was read)
      if self.main == built then self:_apply_main(changes) end
    end,
  })
  self.main = built
  -- another view on screen stays on screen: the files are rebuilt underneath it
  if not self._pane then self.tree = built end
  if following then self:_watch() end
end

-- ── following the disk ─────────────────────────────────────────────────────────

---@private
---@param dir string
function View:_watch_dir(dir)
  if not self._unsubscribe_watch or self._watches[dir] then return end
  self._watches[dir] = (watch.watch(dir))
end

---Start following the folders this view has read. Called when its window appears.
---@private
function View:_watch()
  if self._opts.watch == false or self._unsubscribe_watch then return end
  self._unsubscribe_watch = watch.subscribe(function(dirs)
    self:_changed(dirs)
  end, function()
    -- The watch that covered everything below the root is gone (the helper process ended). What
    -- was held for a folder below the root was one more reference to that watch: given back, and
    -- taken again as a handle of the folder's own.
    for dir, unwatch in pairs(self._watches) do
      if dir ~= self.root then
        unwatch()
        self._watches[dir] = nil
      end
    end
    self:_watch_loaded()
  end)
  self:_watch_dir(self.root)
  -- also where one watch covers the root: see `_nodes`
  self:_watch_loaded()
end

---Name every folder this view has read to the watcher: a handle per folder on a system without
---recursive handles, one more reference to the watch on the root elsewhere.
---@private
function View:_watch_loaded()
  for id in pairs(self._loaded) do
    local node = self.main:node(id)
    if node and node.path then self:_watch_dir(node.path) end
  end
  for member, id in pairs(self._alias) do
    self:_watch_dir(member)
    self:_watch_dir(id)
  end
end

---Stop following; the handles close when no other view holds them.
---@private
function View:_unwatch()
  if self._unsubscribe_watch then
    self._unsubscribe_watch()
    self._unsubscribe_watch = nil
  end
  for _, unwatch in pairs(self._watches or {}) do
    unwatch()
  end
  self._watches = {}
end

---Folders changed on disk: read again the ones this view has read, and no other.
---@private
---@param dirs string[]
function View:_changed(dirs)
  local seen = {}
  for _, dir in ipairs(dirs) do
    service.invalidate(dir)
    local id = self:id_of(dir)
    -- a folder of a merged line `a/b/c` (the innermost one too, while it is not loaded): what has
    -- to be listed again is the folder the line is in
    local node = self.main:node(id)
    local merged = node and node.data and node.data.chain ~= nil
    if id ~= dir or (merged and not self._loaded[id]) then id = self.main:parent(id) or id end
    if self._loaded[id] and not seen[id] then
      seen[id] = true
      self:refresh_dir(id)
    end
  end
end

---Read the folder `path` lies in again, when this view has read it (an operation on `path` is done).
---A folder the view never read has nothing on screen to bring up to date. A folder the view has no
---line for at all was made by the operation itself (`move x new/dir/`): there the listing that changed
---is the one of the nearest folder above it that the view knows.
---@param path string
---@return boolean reading
function View:refresh_path(path)
  -- the ids of the files, whatever view is on screen
  ---@param dir string
  ---@return string
  local function id_of(dir)
    local line = self._alias[dir]
    return (line and self.main:node(line)) and line or dir
  end
  local parent = list.parent(list.norm(path))
  while parent and list.inside(self.root, parent) and not self.main:node(id_of(parent)) do
    local up = list.parent(parent)
    if not up or up == parent then break end
    parent = up
  end
  if not parent or not list.inside(self.root, parent) then return false end
  local id = id_of(parent)
  if id ~= parent then
    -- a folder inside a merged line `a/b/c` got or lost an entry: the line may be another one now,
    -- and what says so is the listing of the folder the line stands in (as `_changed` reads it)
    service.invalidate(parent)
    id = self.main:parent(id) or id
  end
  if not (self._loaded[id] and self.main:node(id)) then return false end
  self:refresh_dir(id)
  return true
end

---A file operation is done while a view of other sources is on screen: ask its sources again. Once
---for however many operations ended in this tick (a move of ten marked files announces ten). A
---source that lists files (tests, bookmarks) would otherwise show the state before the operation
---until it noticed by itself; the features used to get this through a refresh of everything.
function View:operation_done()
  if not self._pane or self._ask_again then return end
  self._ask_again = true
  vim.schedule(function()
    self._ask_again = nil
    if self._pane and self.win and api.nvim_win_is_valid(self.win) then self:refresh() end
  end)
end

---What a folder that could not be read again is in the tree: gone when it is gone from the disk, an
---empty folder when it is still there (no permission any more, too many open files). Taking it out
---in that case hid a folder that exists; with the next read that works its entries are back.
---@param id string
---@return table[] changes
function View:_unread(id)
  local node = self.main:node(id)
  local stat = node and node.path and vim.uv.fs_stat(node.path)
  if stat and stat.type == "directory" then return self.main:merge_children(id, {}) end
  self._loaded[id] = nil
  return self.main:remove(id)
end

---Read one folder again, without blocking, and take over what changed. At most one read per folder
---runs; a change that arrives meanwhile is answered by one more read after it, however many there were.
---@param id string  The id of a folder this view has read.
function View:refresh_dir(id)
  if self._reading[id] ~= nil then
    self._reading[id] = true
    return
  end
  local node = self.main:node(id)
  if not node or not node.path then return end
  self._reading[id] = false
  local generation = self._generation
  local dir = node.path --[[@as string]]
  service.invalidate(dir)
  service.list(dir, function(entries)
    -- the view shows another tree by now: this answer belongs to none of its folders
    if generation ~= self._generation then return end
    ---Take the answer over. Until here the folder counts as being read: a change that arrives while
    ---the slices below are still on their way waits for them and is answered by one more read.
    ---@param nodes Filetree.Node[]|nil
    local function finish(nodes)
      if generation ~= self._generation then return end
      local again = self._reading[id]
      self._reading[id] = nil
      if not self.main:node(id) then return end
      self:sync_cursor()
      if nodes then
        self:_apply_main(self.main:merge_children(id, nodes))
      elseif id ~= self.root then
        self:_apply_main(self:_unread(id))
      end
      if again then self:refresh_dir(id) end
    end
    if not entries or #entries < SLICE_FROM then
      finish(entries and self:_nodes(dir, entries, self._loader_fn) or nil)
      return
    end
    -- A large folder in slices, so that no tick of the editor carries all of it: the read has just
    -- ended in this one, sorting and making nodes takes the next, the merge and the lines a third.
    vim.schedule(function()
      if generation ~= self._generation then return end
      local nodes = self:_nodes(dir, entries, self._loader_fn)
      vim.schedule(function()
        finish(nodes)
      end)
    end)
  end)
end

-- ── buffer ─────────────────────────────────────────────────────────────────────

---@private
---@return integer buf
function View:_ensure_buf()
  if self.buf and api.nvim_buf_is_valid(self.buf) then return self.buf end
  local buf = api.nvim_create_buf(false, true)
  self.buf = buf
  by_buf[buf] = self
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = false
  -- set before FileType, so that whoever reacts to the filetype can already ask which view this is
  vim.b[buf].filetree_view = self.view_name
  require("filetree.native.action").attach(self, buf)
  if (tonumber(self._opts.sticky_parents) or 0) > 0 then
    -- A click on a pinned folder jumps to it; every other click is Vim's. Set before FileType: a
    -- mapping somebody sets on the filetype is theirs and stays.
    vim.keymap.set("n", "<LeftMouse>", function()
      local ok, pos = pcall(vim.fn.getmousepos)
      if ok and sticky.click(self, pos) then return "" end
      return "<LeftMouse>"
    end, { buffer = buf, expr = true, desc = "Jump to a pinned parent folder" })
  end
  self:_draw_all()
  vim.bo[buf].filetype = M.FILETYPE
  api.nvim_create_autocmd("CursorMoved", {
    group = AUGROUP,
    buffer = buf,
    callback = function()
      if
        self.win
        and api.nvim_win_is_valid(self.win)
        and api.nvim_get_current_win() == self.win
      then
        local row = self.tree:row(api.nvim_win_get_cursor(self.win)[1])
        self.cursor_id = row and row.id or self.cursor_id
      end
      self:_sticky("cursor")
      self:_name_float()
    end,
  })
  api.nvim_create_autocmd({ "WinLeave", "BufLeave" }, {
    group = AUGROUP,
    buffer = buf,
    callback = function()
      self:_name_float_close()
    end,
  })
  api.nvim_create_autocmd("BufWipeout", {
    group = AUGROUP,
    buffer = buf,
    callback = function()
      by_buf[buf] = nil
      if self.buf == buf then
        self.buf, self.win = nil, nil
      end
    end,
  })
  return buf
end

---@private
---@param from integer  1-based first row.
---@param count integer
---@return string[]
function View:_texts(from, count)
  local out = {}
  local tree = self.tree
  if tree ~= self.main then
    -- a view of sources, the hits of a search: rendered as they are now
    for i = from, from + count - 1 do
      local row = tree:row(i)
      out[#out + 1] = row and line_of_row(self, row).text or ""
    end
    return out
  end
  -- asked once per call, not per row: a Nerd Font declared after the first lines were written (a
  -- config that sets `vim.g.have_nerd_font` late) makes every remembered text another one
  local nerd = require("lib.nvim.ui.nerd_font").available()
  local icons = (self._opts.icons ~= false and nerd) and 1 or 0
  for i = from, from + count - 1 do
    local row = tree:row(i)
    if not row then
      out[#out + 1] = ""
    else
      local node = row.node
      local state = row.depth * 16
        + (row.expanded and 8 or 0)
        + (row.expandable and 4 or 0)
        + (row.loading and 2 or 0)
        + icons
      -- an entry of the disk only: the line that counts the rest ("N more") keeps its id and changes
      -- its text, and a merged line `a/b/c` is rare enough to render every time
      if node.path == nil or node.data ~= nil then
        out[#out + 1] = line_of_row(self, row).text
      else
        local text = state_of[node] == state and text_of[node] or nil
        if not text then
          text = line_of_row(self, row).text
          text_of[node], state_of[node] = text, state
        end
        out[#out + 1] = text
      end
    end
  end
  return out
end

---@private
---@param fn fun(buf: integer)
function View:_write(fn)
  local buf = self.buf
  if not buf or not api.nvim_buf_is_valid(buf) then return end
  vim.bo[buf].modifiable = true
  local ok, err = pcall(fn, buf)
  vim.bo[buf].modifiable = false
  if not ok then error(err, 0) end
end

---@private
function View:_draw_all()
  self:_write(function(buf)
    api.nvim_buf_set_lines(buf, 0, -1, false, self:_texts(1, self.tree:count()))
  end)
  self:_after_draw()
end

---Write every line again from the model, without reading the disk.
function View:redraw()
  if self.buf and api.nvim_buf_is_valid(self.buf) then self:_draw_all() end
end

---Write rows of the main tree, when it is the one on screen. While a search is laid over it, the
---main tree keeps changing underneath (a folder read again) and the buffer shows the hits.
---@private
---@param changes Lib.Tree.Splice[]
function View:_apply_main(changes)
  if self.tree == self.main then self:_apply(changes) end
end

---Forget a search without drawing: the tree it lies over is about to be replaced.
---@private
function View:_drop_search()
  local search = self._search
  if not search then return end
  self._search = nil
  self._search_gen = (self._search_gen or 0) + 1
  if search.cancel then search.cancel() end
  self._main_cursor = nil
end

--- Rows a change has to span before the lines it replaces are compared with the ones it brings: for a
--- handful of rows the comparison would cost more than it saves.
local TRIM_FROM = 16

---Write the rows the tree reported as changed.
---@private
---@param changes Lib.Tree.Splice[]
function View:_apply(changes)
  if #changes == 0 then return end
  local buf = self.buf
  if not buf or not api.nvim_buf_is_valid(buf) then return end
  self:_write(function()
    for _, c in ipairs(changes) do
      -- rows are read back from the tree as it is now; a later splice of the same batch corrects what an
      -- earlier one read too early, and the line count is checked below
      local fresh = self:_texts(c.from, c.new_count)
      local first, old_count = c.from - 1, c.old_count
      -- A change that replaces many rows by many rows (another sort order, a whole view built
      -- again) often leaves most lines as they were. Writing a line costs far more than comparing
      -- one: only the rows between the first and the last that differ are written. (A folder that
      -- was read again no longer comes as such a block: the tree core reports its changed rows.)
      if old_count >= TRIM_FROM and #fresh >= TRIM_FROM then
        local stale = api.nvim_buf_get_lines(buf, first, first + old_count, false)
        local head, limit = 0, math.min(#stale, #fresh)
        while head < limit and stale[head + 1] == fresh[head + 1] do
          head = head + 1
        end
        local tail = 0
        limit = limit - head
        while tail < limit and stale[#stale - tail] == fresh[#fresh - tail] do
          tail = tail + 1
        end
        if head > 0 or tail > 0 then
          first, old_count = first + head, #stale - head - tail
          fresh = vim.list_slice(fresh, head + 1, #fresh - tail)
        end
      end
      if old_count > 0 or #fresh > 0 then
        api.nvim_buf_set_lines(buf, first, first + old_count, false, fresh)
      end
    end
  end)
  if api.nvim_buf_line_count(buf) ~= math.max(1, self.tree:count()) then
    self:_draw_all()
    return
  end
  self:_after_draw()
end

---@private
function View:_after_draw()
  -- nodes of a source that start open: their rows are written by a call of _apply of their own
  if self._pane then self._pane:open_pending() end
  bar.update(self)
  self:_place_cursor()
  self:_sticky()
  self:_name_float()
  local buf = self.buf
  for _, fn in ipairs(render_listeners) do
    pcall(fn, buf)
  end
end

---Take the node under the window's cursor as the one the cursor belongs to. Called before the model
---changes: a cursor moved by `nvim_win_set_cursor` reports `CursorMoved` only later, and the rows it
---was moved on are about to shift.
function View:sync_cursor()
  local win = self.win
  if not win or not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= self.buf then
    return
  end
  local row = self.tree:row(api.nvim_win_get_cursor(win)[1])
  if row then self.cursor_id = row.id end
end

---Move the cursor of the tree window to a line; the node there is the one it belongs to from now on.
---@param line integer  1-based.
---@return boolean
function View:set_cursor(line)
  local row = self.tree:row(line)
  if not row then return false end
  self.cursor_id = row.id
  self:_place_cursor()
  return true
end

---Put the window's cursor back on the node it belongs to.
---@private
function View:_place_cursor()
  local win = self.win
  if not win or not api.nvim_win_is_valid(win) or not self.cursor_id then return end
  local row = self.tree:row_of(self.cursor_id)
  if not row then
    -- the node is gone: stay on the line, or on the last one
    row = math.min(api.nvim_win_get_cursor(win)[1], math.max(1, self.tree:count()))
    local at = self.tree:row(row)
    self.cursor_id = at and at.id or nil
  end
  if api.nvim_win_get_cursor(win)[1] ~= row then pcall(api.nvim_win_set_cursor, win, { row, 0 }) end
end

-- ── window ─────────────────────────────────────────────────────────────────────

---@param win integer
---@param fixed false|"width"|"height"  A docked window: pinned width (side) or height (top, bottom) and buffer.
local function window_options(win, fixed)
  -- [0]: local to this window and this buffer, the window's own defaults stay as they are (a file
  -- opened into the same window later, or a split off it, must not inherit a tree's options)
  local wo = vim.wo[win][0]
  wo.number = false
  wo.relativenumber = false
  wo.wrap = false
  wo.spell = false
  wo.list = false
  wo.cursorline = true
  wo.signcolumn = "auto"
  wo.foldcolumn = "0"
  -- a tree has nothing to fold, and an inherited 'foldexpr' is evaluated once per line and change
  wo.foldmethod = "manual"
  wo.foldenable = false
  if fixed then
    if fixed == "height" then
      wo.winfixheight = true
    else
      wo.winfixwidth = true
    end
    if vim.fn.exists("&winfixbuf") == 1 then wo.winfixbuf = true end
  end
end

---Is the window of this view on screen (in the current tab)?
---@return boolean
function View:is_open()
  local win = self.win
  if not win or not api.nvim_win_is_valid(win) then return false end
  if api.nvim_win_get_buf(win) ~= self.buf then return false end
  return api.nvim_win_get_tabpage(win) == api.nvim_get_current_tabpage()
end

---Show the view. An open view at another position is moved there.
---@param position? FiletreeTreePosition  Default: where it was last.
---@param focus? boolean  Enter the tree window (default true).
---@return boolean
function View:open(position, focus)
  position = position or self.position
  if self:is_open() then
    if position == self.position then
      if focus ~= false then api.nvim_set_current_win(self.win) end
      return true
    end
    self:close()
  end
  define_highlights()
  bar.define_highlights()
  decor.start(redraw_views)
  local buf = self:_ensure_buf()
  local origin = api.nvim_get_current_win()
  local win
  if position == "float" then
    local width = math.max(20, math.min(80, vim.o.columns - 8))
    local height = math.max(5, vim.o.lines - 8)
    win = api.nvim_open_win(buf, focus ~= false, {
      relative = "editor",
      width = width,
      height = height,
      row = math.floor((vim.o.lines - height) / 2) - 1,
      col = math.floor((vim.o.columns - width) / 2),
      border = require("lib.nvim.window.border")("rounded"),
      title = " " .. list.basename(self.root) .. " ",
      title_pos = "center",
    })
    window_options(win, false)
  elseif position == "current" then
    win = origin
    self._prev_buf = api.nvim_win_get_buf(win)
    api.nvim_win_set_buf(win, buf)
    window_options(win, false)
  elseif position == "top" or position == "bottom" then
    -- a full-width split at the top or bottom edge, like a quickfix list
    win = api.nvim_open_win(buf, focus ~= false, {
      split = position == "top" and "above" or "below",
      win = -1,
      height = self.height,
    })
    window_options(win, "height")
  else
    -- A full-height split at the edge, made without entering it: a tree that is only shown
    -- (`focus = false`) must not look like a window the user was in and left.
    win = api.nvim_open_win(buf, focus ~= false, {
      split = position == "right" and "right" or "left",
      win = -1,
      width = self.width,
    })
    window_options(win, "width")
  end
  self.win, self.position = win, position
  bar.write(self)
  if position ~= "current" then
    -- closed by `:q`, by a closed tab or by another plugin: the same end as close()
    api.nvim_create_autocmd("WinClosed", {
      group = AUGROUP,
      pattern = tostring(win),
      once = true,
      callback = function()
        if self.win == win then self:_window_gone() end
      end,
    })
  end
  self:_place_cursor()
  if self._pane then
    -- nothing was followed while the window was away: ask the sources again, then follow them
    if self._seen_closed then self._pane:reload() end
    self._pane:start()
  end
  local was_watching = self._unsubscribe_watch ~= nil
  self:_watch()
  if self._seen_closed and not was_watching and self._unsubscribe_watch then
    -- nothing was followed while the window was away: read what this view shows again, in the background
    service.invalidate()
    for id in pairs(self._loaded) do
      self:refresh_dir(id)
    end
  end
  return true
end

---Take the view off the screen. Its state stays.
---@return boolean
function View:close()
  local win = self.win
  if not self:is_open() or not win then return false end
  if self.position == "current" then
    local back = self._prev_buf
    if back and api.nvim_buf_is_valid(back) then
      api.nvim_win_set_buf(win, back)
    else
      api.nvim_win_call(win, function()
        vim.cmd("enew")
      end)
    end
  else
    local others = 0
    for _, other in ipairs(api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(win))) do
      if other ~= win and api.nvim_win_get_config(other).relative == "" then others = others + 1 end
    end
    if self.position == "float" or others > 0 then
      pcall(api.nvim_win_close, win, true)
    else
      -- the only window of its tab: closing it would close the tab (or fail in the last tab), so
      -- the window stays and shows an empty buffer
      if vim.fn.exists("&winfixbuf") == 1 then vim.wo[win][0].winfixbuf = false end
      vim.wo[win][0].winfixwidth = false
      vim.wo[win][0].winfixheight = false
      api.nvim_win_call(win, function()
        vim.cmd("enew")
      end)
    end
  end
  self:_window_gone()
  return true
end

---The window is off the screen: stop following the disk until it is shown again.
---@private
function View:_window_gone()
  self:_name_float_close()
  sticky.close(self)
  self.win = nil
  self._alone_size = nil
  self._seen_closed = true
  self:_unwatch()
  if self._pane then self._pane:stop() end
end

---Give up everything this view holds: its handles and its buffer. The view is not usable afterwards.
function View:dispose()
  self:_window_gone()
  if self._unsubscribe_sparse then self._unsubscribe_sparse() end
  for _, pane in pairs(self._panes) do
    pane:stop()
  end
  self._panes, self._pane = {}, nil
  local buf = self.buf
  if buf and api.nvim_buf_is_valid(buf) then pcall(api.nvim_buf_delete, buf, { force = true }) end
  self.buf = nil
end

-- ── nodes and lines ────────────────────────────────────────────────────────────

---The id a path is shown under: its own, or the merged line it is part of.
---@param path string  Normalized.
---@return string
function View:id_of(path)
  if self._pane then
    local shown = self._pane:id_of(path)
    if shown ~= nil then return shown end
    local section = self:_files_section()
    -- a folder inside a merged line of the files section is shown under that line
    if section then return section:id_of(path) end
    return path
  end
  local id = self._alias[path]
  -- a merged line that was split or removed since leaves its folders their own ids again
  if id and self.main:node(id) then return id end
  return path
end

---@param line integer  1-based.
---@return Lib.Tree.Row|nil
function View:row(line)
  return self.tree:row(line)
end

---@param path string  Normalized.
---@return integer|nil line  1-based.
function View:line_of(path)
  return self.tree:row_of(self:id_of(path))
end

---The row under the cursor of the tree window (the remembered one while the window is closed).
---@return Lib.Tree.Row|nil
function View:current()
  if self:is_open() and self.win then return self.tree:row(api.nvim_win_get_cursor(self.win)[1]) end
  local line = self.cursor_id and self.tree:row_of(self.cursor_id)
  return line and self.tree:row(line) or nil
end

---Open a folder. Read at once, so its children are rows when this returns.
---@param id string
---@return boolean
function View:expand(id)
  self:sync_cursor()
  local row = self.tree:row_of(id)
  if not row or not self.tree:row(row).expandable then return false end
  self:_now(function()
    self:_apply(self.tree:expand(id))
  end)
  return true
end

---@param id string
---@return boolean
function View:collapse(id)
  self:sync_cursor()
  if id == self.root or not self.tree:is_expanded(id) then return false end
  self:_apply(self.tree:collapse(id))
  return true
end

---Open or close the folder on a row; a folder being read is left alone.
---@param id string
function View:toggle(id)
  self:sync_cursor()
  if self.tree:is_expanded(id) then
    self:collapse(id)
  else
    local row = self.tree:row_of(id)
    if row and self.tree:row(row).expandable then self:_apply(self.tree:expand(id)) end
  end
end

---Show `path` although its folder is cut at `max_entries` before it: a revealed entry is the one the
---person asked for, and "N more" is no answer to that. One such entry per folder, the last one asked
---for; it stands behind the entries of the cut, before the line that counts the rest.
---@private
---@param dir string  The folder `path` lies in.
---@param path string
function View:_keep(dir, path)
  if self.tree ~= self.main then return end
  local id = self:id_of(dir)
  local node = self.main:node(id)
  -- only a folder that was read and cut can hide an entry; anything else that is missing is not there
  if not node or not node.path or not self._loaded[id] then return end
  -- asked for already and still no row (a name the listing hides): reading the folder again, on
  -- every buffer the person enters, would bring nothing
  if self._kept[path] then return end
  if not self.main:node(node.path .. "//more") or not vim.uv.fs_lstat(path) then return end
  local before = self._kept_in[node.path]
  if before then self._kept[before] = nil end
  self._kept_in[node.path], self._kept[path] = path, true
  service.invalidate(node.path)
  local entries = service.list_sync(node.path)
  if not entries then return end
  self:_apply_main(self.main:merge_children(id, self:_nodes(node.path, entries, self._loader_fn)))
end

---Make a path a row: open every folder on the way from the root, then put the cursor on it.
---@param path string  Normalized; below the root.
---@return boolean found
function View:reveal(path)
  if self._pane then
    -- another view: the path is a row where a source shows a node for it, and nowhere else
    local id = self._pane:id_of(path)
    if id == nil and self:_files_section() and list.inside(self.root, path) then
      -- the files are a section of this view: open the folders on the way, as in the files view
      local chain = {}
      local current = path ---@type string?
      while current and current ~= self.root do
        table.insert(chain, 1, current)
        current = list.parent(current)
      end
      self:sync_cursor()
      self:_now(function()
        for i = 1, #chain - 1 do
          local folder = self:id_of(chain[i])
          if self.tree:node(folder) and not self.tree:is_expanded(folder) then
            self:_apply(self.tree:expand(folder))
          end
        end
      end)
      id = self._pane:id_of(path)
    end
    if id == nil then return false end
    self:sync_cursor()
    self:_apply(self.tree:reveal(id))
    if not self.tree:row_of(id) then return false end
    self.cursor_id = id
    self:_place_cursor()
    return true
  end
  if not list.inside(self.root, path) then return false end
  local chain = {}
  local current = path ---@type string?
  while current and current ~= self.root do
    table.insert(chain, 1, current)
    current = list.parent(current)
  end
  self:_now(function()
    for i = 1, #chain do
      local id = self:id_of(chain[i])
      if not self.tree:node(id) then
        self:_keep(i > 1 and chain[i - 1] or self.root, chain[i])
        id = self:id_of(chain[i])
      end
      if i < #chain and self.tree:node(id) and not self.tree:is_expanded(id) then
        self:_apply(self.tree:expand(id))
      end
    end
  end)
  local id = self:id_of(path)
  if not self.tree:row_of(id) then return false end
  self.cursor_id = id
  self:_place_cursor()
  return true
end

---Close every folder; with `keep`, the folders on the way to that path stay open.
---@param keep? string  Normalized path.
function View:collapse_all(keep)
  self:sync_cursor()
  if self._pane then
    -- the sections stay open: closed, they would hide that the view has anything in it
    local heads = {}
    for _, section in ipairs(self._pane:sections()) do
      heads[section.id] = true
    end
    local at = self.cursor_id
    while at ~= nil and not heads[at] do
      at = self.tree:parent(at)
    end
    self:_apply(self.tree:collapse_all())
    for _, section in ipairs(self._pane:sections()) do
      self:_apply(self.tree:expand(section.id))
    end
    if at ~= nil then self.cursor_id = at end
    self:_place_cursor()
    if keep then self:reveal(keep) end
    return
  end
  -- the top-level entry the cursor is under, found while its ancestors are still rows
  local top = nil
  local current = self.cursor_id
  while current and current ~= self.root do
    top = current
    current = self.tree:parent(current)
  end
  local first = self.tree:row(2)
  self.cursor_id = top or (first and first.id) or self.root
  self:_apply(self.tree:collapse_all())
  if keep then self:reveal(keep) end
end

---The folders that are open, outermost first.
---@return string[]
function View:expanded_paths()
  local out = {}
  local section = self:_files_section()
  -- the files on screen: the files view, or the files section of a view of sections
  local tree = section and self._pane.tree or self.main
  for id in pairs(section and section.loaded or self._loaded) do
    if id ~= self.root and tree:is_expanded(id) then
      local node = tree:node(id)
      if node then out[#out + 1] = node.path end
    end
  end
  table.sort(out, function(a, b)
    if #a ~= #b then return #a < #b end
    return a < b
  end)
  return out
end

---Open the given folders (the ones that still exist).
---@param paths string[]
function View:expand_paths(paths)
  if self._pane and self:_files_section() then
    self:clear_search()
    self:sync_cursor()
    local sorted = vim.list_slice(paths)
    table.sort(sorted, function(a, b)
      if #a ~= #b then return #a < #b end
      return a < b
    end)
    self:_now(function()
      for _, path in ipairs(sorted) do
        local id = self:id_of(path)
        local node = self.tree:node(id)
        if node and node.kind == "dir" and not self.tree:is_expanded(id) then
          self:_apply(self.tree:expand(id))
        end
      end
    end)
    self:_place_cursor()
    return
  end
  if self._pane then
    -- folders of the files: opened when the files are shown again
    self._deferred[#self._deferred + 1] = function()
      self:expand_paths(paths)
    end
    return
  end
  self:clear_search()
  self:sync_cursor()
  local sorted = vim.list_slice(paths)
  table.sort(sorted, function(a, b)
    return #a < #b
  end)
  local keep = self.cursor_id
  for _, path in ipairs(sorted) do
    local norm = list.norm(path)
    if self:reveal(norm) then self:expand(self:id_of(norm)) end
  end
  self.cursor_id = keep
  self:_place_cursor()
end

-- ── search ─────────────────────────────────────────────────────────────────────
-- The hits of a search are a tree of their own, laid over the view. The main tree is never touched
-- by it: what is open there, where its cursor was, what it has read stays as it is, and clearing the
-- search shows it again. There is nothing to restore, so nothing a late answer could undo.

---@param query string
---@return fun(rel: string): boolean
local function matcher(query)
  -- every word has to occur; lower case matches both cases, an upper-case letter makes it exact
  local exact = query:find("%u") ~= nil
  local words = vim.split(exact and query or query:lower(), "%s+", { trimempty = true })
  return function(rel)
    local text = exact and rel or rel:lower()
    for _, word in ipairs(words) do
      if not text:find(word, 1, true) then return false end
    end
    return true
  end
end

---The hits as nodes: every folder on the way to a hit, folders first, all of them open.
---@param root string
---@param label string
---@param hits string[]  Normalized paths below `root`.
---@param dirs table<string, true>  Which of the hits are folders.
---@param more integer  Hits that are not shown.
---@return Filetree.Node root_node
---@return table<string, true> expanded
local function overlay_nodes(root, label, hits, dirs, more)
  local nodes = { [root] = { id = root, label = label, kind = "dir", path = root, children = {} } }
  local expanded = { [root] = true }
  local function folder(path)
    local node = nodes[path]
    if node then return node end
    node = { id = path, label = list.basename(path), kind = "dir", path = path, children = {} }
    nodes[path] = node
    expanded[path] = true
    table.insert(folder(list.parent(path) or root).children, node)
    return node
  end
  for _, path in ipairs(hits) do
    if dirs[path] then
      folder(path)
    elseif not nodes[path] then
      local node = { id = path, label = list.basename(path), kind = "file", path = path }
      nodes[path] = node
      table.insert(folder(list.parent(path) or root).children, node)
    end
  end
  for _, node in pairs(nodes) do
    if node.children then
      table.sort(node.children, function(a, b)
        if (a.kind == "dir") ~= (b.kind == "dir") then return a.kind == "dir" end
        local la, lb = a.label:lower(), b.label:lower()
        if la ~= lb then return la < lb end
        return a.label < b.label
      end)
    end
  end
  if more > 0 then
    table.insert(nodes[root].children, {
      id = root .. "//more",
      label = ("… %d more hits (showing %d, narrow the search)"):format(more, #hits),
      kind = "more",
    })
  end
  return nodes[root], expanded
end

---Draw the hits found so far.
---@private
function View:_search_draw()
  local search = self._search
  if not search then return end
  search.pending = false
  local state = search.done and "" or " …"
  local label = ("%s  /%s  %d%s"):format(
    list.basename(self.root),
    search.query,
    search.total,
    state
  )
  local root_node, expanded =
    overlay_nodes(self.root, label, search.hits, search.dirs, search.total - #search.hits)
  self.tree = tree_core.new({ root = root_node, expanded = expanded })
  -- the cursor goes to the first hit unless it is on one that is still there
  if not (self.cursor_id and self.tree:row_of(self.cursor_id) and self.cursor_id ~= self.root) then
    local first = nil
    for i = 2, self.tree:count() do
      local row = self.tree:row(i) --[[@as Lib.Tree.Row]]
      if row.node.kind == "file" then
        first = row.id
        break
      end
    end
    self.cursor_id = first or (self.tree:row(2) and self.tree:row(2).id) or self.root
  end
  self:_draw_all()
end

---Show the entries whose path below the root contains every word of `query`: at once from what the
---view has read, and from every folder below the root as the listing comes in. An empty query clears.
---@param query string
---@return boolean searching
function View:search(query)
  query = vim.trim(query or "")
  if query == "" then
    self:clear_search()
    return false
  end
  -- the search lists files below the root; a view without the files has no folder to search
  if self._pane and not self:_files_section() then return false end
  if not self._search then
    self:sync_cursor()
    self._main_cursor = self.cursor_id
  elseif self._search.cancel then
    self._search.cancel()
  end
  self._search_gen = (self._search_gen or 0) + 1
  local gen = self._search_gen
  local matches = matcher(query)
  local prefix = #list.join(self.root, "")
  ---@type Filetree.View.Search
  local search = {
    query = query,
    hits = {},
    total = 0,
    dirs = {},
    known = {},
    max = self._opts.search_max or 1000,
    done = false,
    pending = false,
  }
  self._search = search
  ---@param paths string[]
  ---@param from_view boolean  Paths the view has read (else: from the listing).
  local function add(paths, from_view)
    for _, path in ipairs(paths) do
      if (from_view or not search.known[path]) and matches(path:sub(prefix + 1)) then
        if from_view then search.known[path] = true end
        search.total = search.total + 1
        -- beyond the limit a hit is only counted: a one-letter query in a huge tree keeps no list
        if #search.hits < search.max then
          search.hits[#search.hits + 1] = path
          if from_view and self._known_dirs[path] then search.dirs[path] = true end
        end
      end
    end
  end
  -- what the view has read and is still in the tree (a file deleted since is no hit)
  local known = {}
  for path in pairs(self._known) do
    if self.main:node(self:id_of(path)) then
      known[#known + 1] = path
    else
      self._known[path], self._known_dirs[path] = nil, nil
    end
  end
  table.sort(known)
  add(known, true)
  search.cancel = require("filetree.native.fs.deep").files(self.root, function(batch)
    -- an answer of a search that was replaced or cleared never reaches the screen
    if gen ~= self._search_gen or self._search ~= search then return end
    local before = search.total
    add(batch, false)
    if search.total ~= before and not search.pending then
      search.pending = true
      vim.defer_fn(function()
        if gen == self._search_gen and self._search == search then self:_search_draw() end
      end, 60)
    end
  end, function()
    if gen ~= self._search_gen or self._search ~= search then return end
    search.done = true
    self:_search_draw()
  end, self._opts.search_tier and { tier = self._opts.search_tier } or nil)
  self:_search_draw()
  return true
end

---Leave the search: the main tree is shown again, as it was. Safe to call without a search.
---@return boolean cleared
function View:clear_search()
  local search = self._search
  if not search then return false end
  self._search = nil
  self._search_gen = (self._search_gen or 0) + 1
  if search.cancel then search.cancel() end
  -- back to what the search was laid over: the files, or the view of sections it was started in
  self.tree = self._pane and self._pane.tree or self.main
  self.cursor_id = self._main_cursor
  self._main_cursor = nil
  if self.buf and api.nvim_buf_is_valid(self.buf) then self:_draw_all() end
  return true
end

---The search in force, or nil.
---@return { query: string, hits: integer, done: boolean }|nil
function View:searching()
  local search = self._search
  if not search then return nil end
  return { query = search.query, hits = search.total, done = search.done }
end

-- ── whole-tree changes ─────────────────────────────────────────────────────────

---Read every folder that was read before again and take over what changed. Open folders stay open.
function View:refresh()
  self:sync_cursor()
  if self._pane then
    self._pane:reload()
    self:_after_draw()
    return
  end
  service.invalidate()
  local ids = vim.tbl_keys(self._loaded)
  table.sort(ids, function(a, b)
    if #a ~= #b then return #a < #b end
    return a < b
  end)
  self._alias, self._chains = {}, {}
  local changed = false
  for _, id in ipairs(ids) do
    local node = self.main:node(id)
    if not node then
      self._loaded[id] = nil
    else
      local entries = service.list_sync(node.path)
      local changes
      if entries then
        changes = self.main:merge_children(id, self:_nodes(node.path, entries, self._loader_fn))
      else
        changes = self:_unread(id)
      end
      -- applied per folder: the splices of one operation are in terms of the rows as that operation
      -- left them, and the next folder's would be read against a tree that has moved on
      changed = changed or #changes > 0
      self:_apply_main(changes)
    end
  end
  -- a refresh may change nothing on screen and still has to reach whoever decorates the tree
  if not changed and self.tree == self.main then self:_after_draw() end
end

---Build the tree again from the cache: for a change of what is listed (sort order, hidden names).
---@package
function View:_relist()
  if self._pane then
    -- the files section of the view on screen lists with the new order at once
    if self:_files_section() then
      self:sync_cursor()
      self._pane:reload("files")
    end
    -- once, however often the listing changed meanwhile
    if not self._relist_pending then
      self._relist_pending = true
      self._deferred[#self._deferred + 1] = function()
        self._relist_pending = nil
        self:_relist()
      end
    end
    return
  end
  self:sync_cursor()
  local open = self:expanded_paths()
  local hidden_open = {}
  for id in pairs(self._hidden_open) do
    if self.main:is_expanded(id) then hidden_open[#hidden_open + 1] = id end
  end
  table.sort(hidden_open, function(a, b)
    return #a < #b
  end)
  local cursor = self.cursor_id
  self:_build()
  self:_draw_all()
  self:expand_paths(open)
  for _, id in ipairs(hidden_open) do
    self:expand(id)
  end
  if cursor and self.tree:row_of(cursor) then
    self.cursor_id = cursor
    self:_place_cursor()
  end
end

---Show another directory. The root it replaces is remembered (`root_back`).
---@param root string
---@param opts? { history?: boolean }  `history = false`: a step through the history itself, nothing is remembered.
---@return boolean
function View:set_root(root, opts)
  root = list.norm(root)
  if root == self.root then return true end
  local stat = vim.uv.fs_stat(root)
  if not stat or stat.type ~= "directory" then return false end
  if not opts or opts.history ~= false then
    local back = self._root_back
    back[#back + 1] = self.root
    -- the oldest goes first: the history is for "where was I", not a log
    if #back > ROOT_HISTORY then table.remove(back, 1) end
    self._root_forward = {}
  end
  self.root = root
  if self._pane then
    -- a source is asked with the root of the view: the one on screen is asked again now, the others
    -- when they are shown
    self._files_cursor = nil
    self:_build()
    self:sync_cursor()
    self._pane:reload()
    require("filetree.native").roots_changed()
    return true
  end
  self.cursor_id = nil
  self:_build()
  if self.buf and api.nvim_buf_is_valid(self.buf) then self:_draw_all() end
  require("filetree.native").roots_changed()
  return true
end

---Go back to the root the tree showed before this one, or forward again. The cursor lands on the
---root it came from when that lies below the new one. Roots that are gone are passed over.
---@param step integer  -1: back, 1: forward.
---@return boolean moved  false at the end of the history.
function View:root_step(step)
  local from, to = self._root_back, self._root_forward
  if step > 0 then
    from, to = to, from
  end
  while #from > 0 do
    local target = table.remove(from)
    local came_from = self.root
    if target ~= came_from and self:set_root(target, { history = false }) then
      to[#to + 1] = came_from
      if list.inside(target, came_from) then self:reveal(came_from) end
      return true
    end
  end
  return false
end

---Open every folder below a node, level by level, until `max` folders were opened.
---@param id? any  Default: the root (every section of a view of sources).
---@param max? integer  Folders opened at most (default: `expand_all_max`, 200).
---@return integer opened
---@return integer left  Folders that are on screen and still closed.
function View:expand_all(id, max)
  max = max or self._opts.expand_all_max or 200
  self:sync_cursor()
  local tree = self.tree
  ---@type table<any, true>  Asked once: a folder that cannot be read is not asked again and again.
  local tried = {}
  -- what a sparse checkout leaves out was left out for a reason, and may be most of the repository:
  -- only opened when the node asked for is hidden itself
  local from = id ~= nil and tree:node(id) or nil
  local with_hidden = from ~= nil and from.kind == "hidden"
  ---The closed folders in the subtree of `id` (all rows without it), shallowest first.
  ---@return any[]
  local function closed()
    local first, last = 1, tree:count()
    if id ~= nil then
      local at = tree:row_of(id)
      if not at then return {} end
      local depth = tree:row(at).depth
      first, last = at, at
      while tree:row(last + 1) and tree:row(last + 1).depth > depth do
        last = last + 1
      end
    end
    local out = {}
    for i = first, last do
      local row = tree:row(i) --[[@as Lib.Tree.Row]]
      local node = row.node
      -- a link to a folder is not followed: it may point back up
      local link = type(node.data) == "table" and node.data.is_link == true
      if
        row.expandable
        and not row.expanded
        and not row.loading
        and not link
        and (with_hidden or node.kind ~= "hidden")
        and not tried[row.id]
      then
        out[#out + 1] = { id = row.id, depth = row.depth }
      end
    end
    table.sort(out, function(a, b)
      return a.depth < b.depth
    end)
    return out
  end
  local opened = 0
  self:_now(function()
    while opened < max do
      local todo = closed()
      if #todo == 0 then break end
      local progressed = false
      for _, item in ipairs(todo) do
        if opened >= max then break end
        if tree:node(item.id) and not tree:is_expanded(item.id) then
          tried[item.id] = true
          self:_apply(tree:expand(item.id))
          local at = tree:row_of(item.id)
          -- a folder that could not be read (deleted since, no permission) is no folder opened
          if tree:is_expanded(item.id) and not (at and tree:row(at).error) then
            opened = opened + 1
          end
          progressed = true
        end
      end
      if not progressed then break end
    end
  end)
  self:_place_cursor()
  tried = {}
  return opened, #closed()
end

--- The decorator a status sort follows.
local SORT_DECORATOR = { git = "git", diagnostics = "diagnostics" }

---Where an entry stands for the sort in force when it goes by a status (git, diagnostics); nil for
---every other sort.
---@return (fun(entry: Filetree.Fs.Entry): number|nil)|nil
function View:_sort_rank()
  local name = SORT_DECORATOR[self.sort.kind]
  if not name then return nil end
  return function(entry)
    return decor.rank(name, list.norm(entry.path), entry.is_dir)
  end
end

---@param kind FiletreeSortKind
---@param descending? boolean
function View:set_sort(kind, descending)
  self.sort = { kind = kind, descending = descending == true }
  local name = SORT_DECORATOR[kind]
  self._sort_version = name and decor.version(name) or nil
  self:_relist()
end

---Show or hide the names `opts.hide` matches.
---@param hidden boolean
function View:set_hide_ignored(hidden)
  if self.hide_ignored == hidden then return end
  self.hide_ignored = hidden
  self:_relist()
end

-- ── views ──────────────────────────────────────────────────────────────────────
-- A view is what the window shows: the files, or the nodes of registered sources. Switching replaces
-- the tree on screen the way a search does and touches neither the window nor the files' tree, so
-- position and width stay, and the files come back as they were left.

---@type Filetree.View.Spec
local FILES = { name = "files", sources = { "files" } }

---@param spec Filetree.View.Spec
---@return boolean
local function is_files(spec)
  return #spec.sources == 1 and spec.sources[1] == "files"
end

---The views there are, in the order of the view bar.
---@return Filetree.View.Spec[]
function View:views()
  local specs = self._opts.views and self._opts.views() or nil
  if type(specs) ~= "table" or #specs == 0 then return { FILES } end
  return specs
end

---The editor buffer the tree belongs to: the one in the window a file would open in.
---@return integer|nil
function View:alt_buf()
  ---@param win integer
  ---@return integer|nil
  local function editor_buf(win)
    if not win or win == 0 or not api.nvim_win_is_valid(win) or win == self.win then return nil end
    if api.nvim_win_get_config(win).relative ~= "" then return nil end
    local buf = api.nvim_win_get_buf(win)
    if by_buf[buf] ~= nil or vim.bo[buf].buftype ~= "" then return nil end
    return buf
  end
  if self.position == "current" and self._prev_buf and api.nvim_buf_is_valid(self._prev_buf) then
    return self._prev_buf
  end
  local buf = editor_buf(api.nvim_get_current_win())
    or editor_buf(vim.fn.win_getid(vim.fn.winnr("#")))
  if buf then return buf end
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    buf = editor_buf(win)
    if buf then return buf end
  end
  return nil
end

---What a source or an action of this view is called with.
---@param source? string  The source in question.
---@return Filetree.Ctx
function View:ctx(source)
  return {
    root = self.root,
    cwd = list.norm(vim.fn.getcwd()),
    win = self.win or 0,
    view = self.view_name,
    source = source,
    alt_buf = self:alt_buf(),
  }
end

---The source a node of the tree on screen came from.
---@param id any
---@return string
function View:source_of(id)
  -- the hits of a search are files, whatever view the search was started in
  if not self._pane or self._search then return "files" end
  return (id ~= nil and self._pane:source_of(id)) or self._pane.sources[1]
end

---The sources of the view on screen.
---@return string[]
function View:sources()
  if not self._pane then return { "files" } end
  return vim.list_slice(self._pane.sources)
end

---The number the view bar shows next to a view: how many of its nodes carry a status. nil for the
---files and for a view that was never shown (a source is not asked for the sake of the bar).
---@param name string
---@return integer|nil
function View:count_of(name)
  local pane = self._panes[name]
  if not pane then return nil end
  return pane:count()
end

---@return boolean
function View:bar_enabled()
  return self._opts.view_bar ~= false
end

---Show the next (`step = 1`) or the previous (`-1`) view, wrapping. A view none of whose sources
---can load right now is passed over.
---@param step integer
---@return boolean switched
function View:cycle(step)
  local specs = self:views()
  local at = 1
  for i, spec in ipairs(specs) do
    if spec.name == self.view_name then at = i end
  end
  for _ = 1, #specs - 1 do
    at = ((at - 1 + step) % #specs) + 1
    if bar.available(specs[at]) then return (self:show(specs[at].name)) end
  end
  return false
end

---The sections of the view on screen: one per source, with whether it could load. Empty for the files.
---@return Filetree.Pane.Section[]
function View:sections()
  return self._pane and self._pane:sections() or {}
end

---The files as a section of the view on screen, when that view is one of sections and lists them.
---@private
---@return Filetree.FilesSection|nil
function View:_files_section()
  local pane = self._pane
  if not pane or not vim.tbl_contains(pane.sources, "files") then return nil end
  return self._file_sections[pane.name]
end

---@private
---@param spec Filetree.View.Spec
---@return Filetree.Pane
function View:_pane_of(spec)
  local pane = self._panes[spec.name]
  if pane and vim.deep_equal(pane.sources, spec.sources) then
    -- nothing was followed while another view was shown, and the root directory may be another one:
    -- ask the sources again, open nodes stay open
    pane:reload()
    return pane
  end
  if pane then pane:stop() end
  pane = pane_mod.new(spec.name, spec.sources, {
    ctx = function(source)
      return self:ctx(source)
    end,
    entry = function(source)
      if source ~= "files" then return nil end
      local section = self._file_sections[spec.name]
      if not section then
        section = require("filetree.native.source.files_section").new(self)
        self._file_sections[spec.name] = section
      end
      return section.entry
    end,
    before = function()
      if self._pane == pane and not self._search then self:sync_cursor() end
    end,
    apply = function(changes)
      -- the hits of a search lie over the view: its tree changes underneath, the lines are
      -- written when the search is left
      if self._pane ~= pane or self._search then return end
      self.tree = pane.tree
      self:_apply(changes)
    end,
    redraw = function()
      if self._pane ~= pane or self._search then return end
      self.tree = pane.tree
      if self.buf and api.nvim_buf_is_valid(self.buf) then self:_draw_all() end
    end,
    focus = function(id)
      -- not while the user is in the tree: the cursor there is theirs
      if self._pane ~= pane or not self:is_open() then return end
      if api.nvim_get_current_win() == self.win then return end
      self:_apply(self.tree:reveal(id))
      if not self.tree:row_of(id) then return end
      self.cursor_id = id
      self:_place_cursor()
    end,
  })
  self._panes[spec.name] = pane
  return pane
end

---The spec of a view of sources by name; nil for the files and for a name no view has.
---@private
---@param name string
---@return Filetree.View.Spec|nil
function View:_spec_of(name)
  for _, spec in ipairs(self:views()) do
    if spec.name == name then return (not is_files(spec)) and spec or nil end
  end
  return nil
end

---The ids of the open nodes of a view of sources, top to bottom (a folder before what is in it),
---section heads among them. A list, also an empty one, says what is open: everything closed by hand
---is `{}`. nil says that nothing is known: the view was never shown and nobody set anything for it
---(then what `set_open_nodes` was last asked for is answered). The files have paths for this
---(`expanded_paths`).
---@param name? string  Default: the view on screen.
---@return (string|number)[]|nil ids  nil for the files, and for a view nothing is known of.
function View:open_nodes(name)
  name = name or self.view_name
  if name == "files" then return nil end
  local pane = self._panes[name]
  if pane and self:_spec_of(name) then return pane:open_nodes() end
  local wanted = self._open_wanted[name]
  return wanted and vim.deepcopy(wanted) or nil
end

---Have exactly these nodes of a view of sources open (see `Pane:set_open`). A view that was not
---shown yet takes them over when it is, and so does a view nobody registered yet (a plugin that is
---set up after the session was loaded): the ids are kept under the name.
---@param name string
---@param ids (string|number)[]
---@return boolean ok  false for the files.
function View:set_open_nodes(name, ids)
  if type(ids) ~= "table" or type(name) ~= "string" or name == "" or name == "files" then
    return false
  end
  local clean = {}
  for _, id in ipairs(ids) do
    -- what can be written down and read back: a string, or a number that is one
    local kind = type(id)
    if kind == "string" or (kind == "number" and id == id and math.abs(id) ~= math.huge) then
      clean[#clean + 1] = id
    end
  end
  local pane = self._panes[name]
  if not pane or not self:_spec_of(name) then
    self._open_wanted[name] = clean
    return true
  end
  if pane == self._pane then self:sync_cursor() end
  pane:set_open(clean)
  return true
end

---Show another view in this window. The window stays where it is and as wide as it is; every view
---keeps its own cursor and its open nodes.
---@param name string
---@return boolean ok
---@return string|nil reason
function View:show(name)
  local spec = nil
  local names = {}
  for _, candidate in ipairs(self:views()) do
    names[#names + 1] = candidate.name
    if candidate.name == name then spec = candidate end
  end
  if not spec then
    return false, ("no view %q (views: %s)"):format(tostring(name), table.concat(names, ", "))
  end
  if name == self.view_name and (is_files(spec) or self._pane) then return true, nil end
  self:sync_cursor()
  self:clear_search()
  if self._pane then
    self._pane.cursor_id = self.cursor_id
    self._pane:stop()
  else
    self._files_cursor = self.cursor_id
  end
  self.view_name = name
  if is_files(spec) then
    self._pane = nil
    self.tree = self.main
    self.cursor_id = self._files_cursor
    local deferred = self._deferred
    self._deferred = {}
    for _, fn in ipairs(deferred) do
      fn()
    end
  else
    local pane = self:_pane_of(spec)
    -- what somebody asked to have open before the view was ever shown (`set_open_nodes`): taken over
    -- while the view is not on screen yet, its lines are written below
    local wanted = self._open_wanted[name]
    if wanted then
      self._open_wanted[name] = nil
      pane:set_open(wanted)
    end
    self._pane = pane
    self.tree = pane.tree
    local first = pane.tree:row(1)
    self.cursor_id = pane.cursor_id or (first and first.id) or nil
    if self:is_open() then pane:start() end
  end
  local buf = self.buf
  if buf and api.nvim_buf_is_valid(buf) then
    vim.b[buf].filetree_view = name
    self:_draw_all()
    require("filetree.native.action").reload(self)
    pcall(api.nvim_exec_autocmds, "User", {
      pattern = "FiletreeView",
      modeline = false,
      data = { buf = buf, view = name },
    })
  end
  return true, nil
end

---A source was registered, replaced or removed: a view that shows it asks it again.
---@param source string
function View:source_changed(source)
  for _, pane in pairs(self._panes) do
    if vim.tbl_contains(pane.sources, source) then
      if pane == self._pane then
        self:sync_cursor()
        local started = pane:started()
        pane:stop()
        -- in place: what was open is open again, what was closed by hand stays closed
        pane:build(true)
        if started then pane:start() end
        self.tree = pane.tree
        if self.buf and api.nvim_buf_is_valid(self.buf) then self:_draw_all() end
      end
      -- a view that is not on screen asks its sources when it is shown
    end
  end
end

-- ── module ─────────────────────────────────────────────────────────────────────

---@param opts Filetree.View.Opts
---@return Filetree.View
function M.new(opts)
  ---@type Filetree.View
  local self = setmetatable({
    root = list.norm(opts.root),
    position = opts.position or "left",
    width = opts.width or 32,
    height = opts.height or 15,
    sort = { kind = "name", descending = false },
    hide_ignored = false,
    _sync = false,
    _loaded = {},
    _alias = {},
    _chains = {},
    _root_back = {},
    _root_forward = {},
    _open_wanted = {},
    _kept = {},
    _kept_in = {},
    _watches = {},
    _reading = {},
    _known = {},
    _known_dirs = {},
    _generation = 0,
    _opts = opts,
    view_name = "files",
    _panes = {},
    _file_sections = {},
    _deferred = {},
  }, View)
  self:_build()
  self._unsubscribe_sparse = sparse.subscribe(function(top)
    self:_hidden_changed(top)
  end)
  return self
end

---The view a buffer belongs to.
---@param buf integer
---@return Filetree.View|nil
function M.of_buf(buf)
  return by_buf[buf]
end

---Call `fn(bufnr)` after a view wrote its buffer. Returns an unsubscribe function.
---@param fn fun(bufnr: integer?)
---@return fun()
function M.on_render(fn)
  render_listeners[#render_listeners + 1] = fn
  return function()
    for i, listener in ipairs(render_listeners) do
      if listener == fn then
        table.remove(render_listeners, i)
        break
      end
    end
  end
end

---Ask every open tree window to draw again (its lines are untouched, only what is drawn on them).
redraw_views = function()
  for _, view in pairs(by_buf) do
    local win = view.win
    -- sorted by a status: the order follows when a status changes (not on every redraw)
    local name = SORT_DECORATOR[view.sort.kind]
    local version = name and decor.version(name) or nil
    if version and version ~= view._sort_version then
      view._sort_version = version
      view:_relist()
    end
    if win and api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == view.buf then
      -- `valid = false` re-runs the decoration provider for the window without touching the buffer
      if not pcall(api.nvim__redraw, { win = win, valid = false }) then vim.cmd("redraw") end
      sticky.redraw(view)
    end
  end
end

---The columns the text of a window may use.
---@param win? integer
---@return integer
local function width_of(win)
  local width = win and text_width[win]
  if width then return width end
  if win and api.nvim_win_is_valid(win) then
    local info = vim.fn.getwininfo(win)[1]
    return api.nvim_win_get_width(win) - (info and info.textoff or 0)
  end
  return 80
end

---What stands right of the name of a row, badges first, then columns, each kind in registration
---order.
---@param row Lib.Tree.Row
---@param badges Filetree.Decor.Drawn[]
---@param line Filetree.Line
---@return Filetree.RightItem[]
local function right_of(row, badges, line)
  local node = row.node
  local right = {}
  -- what the source itself says about the node (a count, a line number), at the far right
  if type(node.columns) == "table" then
    for _, text in ipairs(node.columns) do
      text = tostring(text)
      if text ~= "" then
        right[#right + 1] = {
          text = text,
          hl = "FiletreeMore",
          width = vim.fn.strdisplaywidth(text),
          slot = "column",
          priority = 0,
        }
      end
    end
  end
  for _, badge in ipairs(badges) do
    -- a sign stands over the indent; a row without indent has no room there, and the tree has no
    -- sign column: there it stands with the badges
    local own_place = badge.slot == "name"
      or badge.slot == "line"
      or (badge.slot == "sign" and line.sign_col ~= nil)
    if not own_place and badge.text and badge.text ~= "" then
      right[#right + 1] = {
        text = badge.text,
        hl = badge.hl,
        width = vim.fn.strdisplaywidth(badge.text),
        slot = badge.slot == "column" and "column" or "badge",
        priority = badge.priority,
      }
    end
  end
  if #right < 2 then return right end
  local ordered = {}
  for _, slot in ipairs({ "badge", "column" }) do
    for _, item in ipairs(right) do
      if item.slot == slot then ordered[#ordered + 1] = item end
    end
  end
  return ordered
end

---@class Filetree.NameCut
---@field col integer  Byte column where the overlay starts (the first byte that is not drawn).
---@field text string  The overlay: the ellipsis, padded to where the items right of the name begin.
---@field name string  The full name, as the buffer line holds it.
---@field name_col integer  Display column where the name starts.

---How far a window is scrolled sideways (0 on a Neovim that does not say).
---@param win? integer
---@return integer
local function scrolled(win)
  if not win then return 0 end
  if left_col[win] then return left_col[win] end
  if not api.nvim_win_is_valid(win) then return 0 end
  local info = vim.fn.getwininfo(win)[1]
  return info and info.leftcol or 0
end

---Where the name of a line is cut when the line may use `room` columns; nil when it fits.
---@param line Filetree.Line
---@param room integer
---@return Filetree.NameCut?
local function cut_of(line, room)
  local sw = vim.fn.strdisplaywidth
  if sw(line.text) <= room then return nil end
  local head = line.text:sub(1, line.name_start)
  local name = line.text:sub(line.name_start + 1)
  local head_width = sw(head)
  local short = columns.truncate(name, room - head_width, sw)
  -- `short` is what stays of the name plus the ellipsis, or nothing at all
  local kept = short == "" and 0 or (#short - #columns.ELLIPSIS)
  local mark = short == "" and "" or columns.ELLIPSIS
  local pad = math.max(0, room - head_width - sw(short))
  return {
    col = line.name_start + kept,
    text = mark .. (" "):rep(pad),
    name = name,
    name_col = head_width,
  }
end

---One row measured for a window: its line, what is drawn right of the name, and where the name is cut.
---@param view Filetree.View
---@param row Lib.Tree.Row
---@param win? integer
---@return Filetree.Line line
---@return Filetree.Decor.Drawn[] badges
---@return Filetree.RightLayout layout
---@return Filetree.NameCut? cut
local function measure(view, row, win)
  local line = line_of_row(view, row)
  local node = row.node
  local badges = QUIET[node.kind] and {} or decor.badges(node, row.expandable or node.kind == "dir")
  local right = QUIET[node.kind] and {} or right_of(row, badges, line)
  local text_width_full = vim.fn.strdisplaywidth(line.text)
  -- `label_first`: the label is what the row is for (the text of a finding), so what stands right of
  -- it gives way before one character of it is cut
  local layout = columns.layout(
    width_of(win),
    text_width_full,
    right,
    node.label_first == true and { min_name = text_width_full } or nil
  )
  return line, badges, layout, cut_of(line, layout.name_width)
end

---Columns the longest visible row needs in full: its text, what is drawn right of the name and the
---offset of the text in the window. Rows scrolled out of the window do not count; a view without a
---window counts every row.
---@return integer
function View:content_width()
  local first, last = 1, self.tree:count()
  local offset = 0
  if self:is_open() and self.win then
    local info = vim.fn.getwininfo(self.win)[1]
    if info then
      first, last = math.max(1, info.topline), math.min(last, info.botline)
      offset = info.textoff or 0
    end
  end
  local widest = 0
  for i = first, last do
    local row = self.tree:row(i)
    if row then
      local line = line_of_row(self, row)
      local node = row.node
      local badges = QUIET[node.kind] and {}
        or decor.badges(node, row.expandable or node.kind == "dir")
      local need = vim.fn.strdisplaywidth(line.text)
      for _, item in ipairs(QUIET[node.kind] and {} or right_of(row, badges, line)) do
        need = need + item.width + 1
      end
      widest = math.max(widest, need)
    end
  end
  return widest + offset
end

---`e`: put a side tree on its next width (about 1/6, about 2/6 of the editor, then as wide as the
---longest visible row needs). The step is kept on the view (a tab has one view, so per tab) and the
---width is what a reopened window gets. Only a tree docked left or right has a width to cycle.
---@return integer|nil step  nil when the tree has no side window.
---@return integer|nil width
function View:cycle_width()
  if
    not self:is_open()
    or not self.win
    or (self.position ~= "left" and self.position ~= "right")
  then
    return nil
  end
  local widths = require("filetree.native.width")
  local step = widths.next_step(self._width_step)
  local width = widths.target(step, vim.o.columns, self:content_width())
  pcall(window.set_width, self.win, width)
  self._width_step = step
  self.width = api.nvim_win_get_width(self.win)
  return step, self.width
end

---The full name of a line whose name is drawn cut in `win`, and the display column it starts at;
---nil for a name that fits (and for a buffer that is no tree).
---@param buf integer
---@param lnum integer  0-based.
---@param win? integer
---@return string? name
---@return integer? col
function M.cut_name(buf, lnum, win)
  local view = by_buf[buf]
  local row = view and view.tree:row(lnum + 1)
  if not view or not row then return nil, nil end
  local _, _, _, cut = measure(view, row, win)
  if not cut then return nil, nil end
  return cut.name, cut.name_col
end

---Draw the highlights and badges of one buffer line as ephemeral extmarks. Called by the decoration
---provider for each line on screen; nothing is stored in the buffer.
---@param buf integer
---@param lnum integer  0-based.
---@param win? integer  The window being drawn; its width decides which badges fit.
---@return integer drawn  How many highlights and badges were placed (0 for a buffer that is no tree).
---@param into_buf? integer  Draw into this buffer instead (a copy of the line: a pinned folder).
---@param into_lnum? integer  ... at this line of it (0-based).
function M.decorate_line(buf, lnum, win, into_buf, into_lnum)
  local view = by_buf[buf]
  local row = view and view.tree:row(lnum + 1)
  if not view or not row then return 0 end
  local line, badges, layout, cut = measure(view, row, win)
  local drawn = 0
  local at_buf, at_lnum = into_buf or buf, into_lnum or lnum
  local function mark(col, opts)
    opts.ephemeral = true
    -- counted whether or not it could be placed: outside a redraw an ephemeral mark is refused
    drawn = drawn + 1
    pcall(api.nvim_buf_set_extmark, at_buf, NS, at_lnum, col, opts)
  end
  for _, span in ipairs(line.spans) do
    mark(span.col_start, { end_col = span.col_end, hl_group = span.hl, priority = 90 })
  end

  for _, badge in ipairs(badges) do
    if badge.slot == "name" then
      if badge.hl then
        mark(line.name_start, { end_col = line.name_end, hl_group = badge.hl, priority = 95 })
      end
    elseif badge.slot == "line" then
      if badge.hl then mark(0, { line_hl_group = badge.hl, priority = 80 }) end
    elseif badge.slot == "sign" and line.sign_col and badge.text and badge.text ~= "" then
      -- over the last cell of the indent: the tree has no sign column, and a row below the root
      -- starts with blanks. The last one, not the first: there the sign stood under the parent's
      -- expander and looked like a row of the parent's level. A wide sign (an emoji) ends in that
      -- cell rather than starting there, so it does not cover the row's own expander; that needs
      -- room of plain blanks before it (guides are several bytes per cell)
      local col = line.sign_col
      local extra = vim.fn.strdisplaywidth(badge.text) - 1
      if extra > 0 then
        local before = line.text:sub(1, col)
        local blanks = #before:match(" *$")
        col = col - math.min(extra, blanks)
      end
      mark(
        col,
        { virt_text = { { badge.text, badge.hl } }, virt_text_pos = "overlay", priority = 100 }
      )
    end
  end

  -- the buffer line keeps the whole name (`/`, `y` and a search see it); what does not fit is drawn
  -- over. Not while the window is scrolled sideways: then the person is reading the rest.
  if cut and cut.text ~= "" and scrolled(win) == 0 then
    local last = line.spans[#line.spans]
    mark(cut.col, {
      virt_text = { { cut.text, last and last.hl or nil } },
      virt_text_pos = "overlay",
      hl_mode = "combine",
      priority = 99,
    })
  end

  if #layout.items > 0 then
    local chunks = {}
    for _, item in ipairs(layout.items) do
      chunks[#chunks + 1] = { " " .. item.text, item.hl }
    end
    mark(0, { virt_text = chunks, virt_text_pos = "right_align", priority = 100 })
  end
  return drawn
end

---Bring the folders pinned on top of the window in line with where it is scrolled to.
---@package
---@param reason? "scroll"|"cursor"
function View:_sticky(reason)
  sticky.update(self, tonumber(self._opts.sticky_parents) or 0, reason)
end

---@private
function View:_name_float_close()
  local win = self._name_win
  self._name_win, self._name_shown = nil, nil
  if win and api.nvim_win_is_valid(win) then pcall(api.nvim_win_close, win, true) end
end

---Show the full name of the cursor line next to it while that name is drawn cut; take the float away
---when the cursor is on a name that fits, or the tree is not the window the person is in.
---@package
function View:_name_float()
  local win, buf = self.win, self.buf
  local name, col, lnum
  if
    self._opts.name_float ~= false
    and win
    and buf
    and api.nvim_win_is_valid(win)
    and api.nvim_get_current_win() == win
    and api.nvim_win_get_buf(win) == buf
  then
    lnum = api.nvim_win_get_cursor(win)[1]
    -- what the window is at this very moment: what was noted at the last redraw may be from before
    -- a resize or a scroll
    text_width[win], left_col[win] = nil, nil
    -- scrolled sideways the name is not drawn cut, so there is nothing to complete
    if scrolled(win) == 0 then
      name, col = M.cut_name(buf, lnum - 1, win)
    end
  end
  if not win or not name or not col then
    self:_name_float_close()
    return
  end
  -- every draw of the tree ends here: the float that already says this stays, so that a refresh
  -- while the cursor rests neither flickers nor fires WinClosed and WinNew each time
  local shown = self._name_shown
  local old = self._name_win
  if
    shown
    and old
    and api.nvim_win_is_valid(old)
    and shown.name == name
    and shown.lnum == lnum
    and shown.col == col
  then
    return
  end
  self:_name_float_close()
  local width = math.min(vim.fn.strdisplaywidth(name), math.max(1, vim.o.columns - 2))
  -- above the tree when the tree is a float itself
  local tree_z = api.nvim_win_get_config(win).zindex
  local float_buf = api.nvim_create_buf(false, true)
  vim.bo[float_buf].bufhidden = "wipe"
  api.nvim_buf_set_lines(float_buf, 0, -1, false, { name })
  -- noautocmd: a new window shows the buffer of the window it came from for a moment and fires
  -- WinEnter; nobody may take this float for the tree
  local okay, float = pcall(api.nvim_open_win, float_buf, false, {
    relative = "win",
    win = win,
    bufpos = { lnum - 1, 0 },
    row = 0,
    col = col,
    width = width,
    height = 1,
    style = "minimal",
    focusable = false,
    noautocmd = true,
    zindex = tree_z and (tree_z + 1) or 45,
  })
  if not okay then
    pcall(api.nvim_buf_delete, float_buf, { force = true })
    return
  end
  vim.wo[float][0].winhighlight = "NormalFloat:FiletreeNameFloat"
  vim.wo[float][0].wrap = false
  self._name_win = float
  self._name_shown = { name = name, lnum = lnum, col = col }
end

-- Highlights for the lines on screen only: a status change or a scroll costs the visible rows, never
-- the whole tree.
api.nvim_set_decoration_provider(NS, {
  on_win = function(_, win, buf)
    if by_buf[buf] == nil and sticky.source(buf) == nil then return false end
    -- once per redraw of the window, not once per line
    local info = vim.fn.getwininfo(win)[1]
    text_width[win] = api.nvim_win_get_width(win) - (info and info.textoff or 0)
    left_col[win] = info and info.leftcol or 0
    return true
  end,
  on_line = function(_, win, buf, lnum)
    local tree_buf, rows = sticky.source(buf)
    if tree_buf and rows then
      -- a pinned folder: drawn as the row of the tree it is a copy of
      local row = rows[lnum + 1]
      if row then M.decorate_line(tree_buf, row - 1, win, buf, lnum) end
      return
    end
    M.decorate_line(buf, lnum, win)
  end,
})

api.nvim_create_autocmd("ColorScheme", {
  group = AUGROUP,
  callback = function()
    define_highlights()
    bar.define_highlights()
  end,
})

-- the bar cuts its titles to the width of the window
api.nvim_create_autocmd("WinResized", {
  group = AUGROUP,
  callback = function()
    for _, win in ipairs(vim.v.event.windows or {}) do
      if api.nvim_win_is_valid(win) then
        local view = by_buf[api.nvim_win_get_buf(win)]
        if view and view.win == win then
          bar.update(view)
          view:_sticky()
          view:_name_float()
        end
      end
    end
  end,
})

-- the folders pinned on top follow the scroll position
api.nvim_create_autocmd("WinScrolled", {
  group = AUGROUP,
  callback = function()
    local event = vim.v.event or {}
    if next(event) == nil then
      -- fired by hand (`doautocmd`, a script): no window is named, every tree is looked at
      for _, view in pairs(by_buf) do
        view:_sticky("scroll")
      end
      return
    end
    for key in pairs(event) do
      local win = tonumber(key)
      if win and api.nvim_win_is_valid(win) then
        local view = by_buf[api.nvim_win_get_buf(win)]
        if view and view.win == win then view:_sticky("scroll") end
      end
    end
  end,
})

-- A docked tree that becomes the only window of its tab fills the screen, and the next window split
-- off it (layout_guard after the last editor window closed, a file opened from the tree) leaves it
-- half of that: 'winfixwidth' does not hold against a split of the window itself. The size the tree
-- had beside its last neighbour is noted while that neighbour closes, and given back with the next.

---The windows beside the tree in its tab, floats and `except` left out.
---@param view Filetree.View
---@param except? integer
---@return integer
local function neighbours(view, except)
  local n = 0
  for _, win in ipairs(api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(view.win))) do
    if win ~= view.win and win ~= except and api.nvim_win_get_config(win).relative == "" then
      n = n + 1
    end
  end
  return n
end

---The views whose window is docked at an edge, with whether that edge fixes the width.
---@return { view: Filetree.View, wide: boolean }[]
local function docked()
  local out = {}
  for _, view in pairs(by_buf) do
    local at = view.position
    if
      view.win
      and api.nvim_win_is_valid(view.win)
      and (at == "left" or at == "right" or at == "top" or at == "bottom")
    then
      out[#out + 1] = { view = view, wide = at == "left" or at == "right" }
    end
  end
  return out
end

api.nvim_create_autocmd("WinClosed", {
  group = AUGROUP,
  desc = "[filetree] Note the size of a docked tree whose last neighbour closes",
  callback = function(ev)
    -- fires before the window is gone: the tree still has the size it had beside it
    local closing = tonumber(ev.match)
    -- what was noted per window for drawing goes with the window: ids are not reused, so the two
    -- tables would only ever grow
    if closing then
      text_width[closing], left_col[closing] = nil, nil
    end
    if not closing or not api.nvim_win_is_valid(closing) then return end
    if api.nvim_win_get_config(closing).relative ~= "" then return end
    for _, entry in ipairs(docked()) do
      local view = entry.view
      if
        closing ~= view.win
        and api.nvim_win_get_tabpage(closing) == api.nvim_win_get_tabpage(view.win)
        and neighbours(view, closing) == 0
      then
        view._alone_size = entry.wide and api.nvim_win_get_width(view.win)
          or api.nvim_win_get_height(view.win)
      end
    end
  end,
})

api.nvim_create_autocmd("WinNew", {
  group = AUGROUP,
  desc = "[filetree] Give a docked tree its size back when it has a neighbour again",
  callback = function()
    -- after the command that made the window is through with it
    vim.schedule(function()
      for _, entry in ipairs(docked()) do
        local view = entry.view
        if view._alone_size and neighbours(view) > 0 then
          if entry.wide then
            pcall(window.set_width, view.win, view._alone_size)
          else
            pcall(window.set_height, view.win, view._alone_size)
          end
          view._alone_size = nil
        end
      end
    end)
  end,
})

return M
