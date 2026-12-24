---@module 'filetree.native.source.files'
---@brief The entries of a directory as tree nodes: sorted, filtered, empty folder chains merged.
---@description
--- Turns what `filetree.native.fs.list` read into the nodes the tree shows. Everything a view can
--- change about a listing without reading the disk again happens here: the order, which names are
--- hidden, and whether a chain of folders that hold nothing but one folder is drawn as one line.
---
--- Key responsibilities:
--- - `nodes(entries, opts)`: `Filetree.Node[]` for one folder
--- - Folders first, then by name (case-insensitive), size or modification time
--- - A merged line `a/b/c`: id and `path` are the innermost folder, `data.chain` lists all of them
---
--- A folder with more entries than `max_entries` is cut after sorting, and its last node (`kind =
--- "more"`, no `path`) says so: a cut that is not announced reads as "that is all there is".
---
--- Every folder node has `kind = "dir"`: the tree core calls a folder that turned out empty a leaf,
--- and it has to stay a folder for everything that looks at the node.

local service = require("filetree.native.fs.service")
local listing = require("lib.nvim.fs.listing")

local M = {}

---@class Filetree.Files.Opts
---@field loader fun(node: Filetree.Node, cb: fun(list?: Filetree.Node[], err?: string))  The lazy `children` of every folder node.
---@field sort? { kind: "name"|"size"|"mtime"|"git"|"diagnostics", descending?: boolean }  `git` and `diagnostics`: worst status first, entries without one last (`descending` flips it); they need `rank`.
---@field rank? fun(entry: Filetree.Fs.Entry): number|nil  Where an entry stands for a status sort (smaller = worse); nil = no status.
---@field hide? fun(name: string, path: string): boolean  True for an entry that is not shown.
---@field group_empty? boolean  Merge chains of folders that hold exactly one folder (default true).
---@field group_limit? integer  Folders are only looked into for merging when the listing has at most this many (default 200).
---@field hidden_loader? fun(node: Filetree.Node, cb: fun(list?: Filetree.Node[], err?: string))  The lazy `children` of a hidden folder.
---@field hidden_in? fun(dir: string): boolean  True for a folder a sparse checkout leaves something out of: it is not merged with the one folder it has on disk.
---@field dir? string  The folder the entries are of; needed for `max_entries`.
---@field max_entries? integer  Show at most this many entries of one folder; a last line says how many more there are (default: no limit).
---@field keep? table<string, true>  Paths shown although they lie past `max_entries` (an entry that was revealed).

---@param entry Filetree.Fs.Entry
---@param field string  "size" or "mtime".
---@return number
local function stat_of(entry, field)
  if entry.hidden then return 0 end
  local stat = vim.uv.fs_stat(entry.path)
  if not stat then return 0 end
  if field == "size" then return stat.size end
  return stat.mtime.sec + stat.mtime.nsec / 1e9
end

---@param entries Filetree.Fs.Entry[]
---@param sort { kind: "name"|"size"|"mtime"|"git"|"diagnostics", descending?: boolean }
---@param rank? fun(entry: Filetree.Fs.Entry): number|nil
---@return Filetree.Fs.Entry[]
local function sorted(entries, sort, rank)
  local out = vim.list_slice(entries)
  -- folders first, then the name without regard to case: the one rule of lib.nvim, shared with the
  -- directory browser of pickers.nvim. A size or a time stands before the name, which breaks its ties.
  local first = nil
  if sort.kind == "git" or sort.kind == "diagnostics" then
    -- worst status first; what has none comes after every one that has
    local keys = {}
    for _, entry in ipairs(out) do
      keys[entry] = rank and rank(entry) or math.huge
    end
    first = function(a, b)
      if keys[a] == keys[b] then return nil end
      if sort.descending then return keys[a] > keys[b] end
      return keys[a] < keys[b]
    end
  elseif sort.kind ~= "name" then
    local keys = {}
    for _, entry in ipairs(out) do
      keys[entry] = stat_of(entry, sort.kind)
    end
    first = function(a, b)
      if keys[a] == keys[b] then return nil end
      if sort.descending then return keys[a] > keys[b] end
      return keys[a] < keys[b]
    end
  end
  table.sort(
    out,
    listing.sorter({
      descending = sort.kind == "name" and sort.descending == true,
      first = first,
    })
  )
  return out
end

---The chain a folder starts when it holds exactly one visible entry and that is a folder.
---@param entry Filetree.Fs.Entry
---@param hide fun(name: string, path: string): boolean
---@param hidden_in? fun(dir: string): boolean
---@return string[] chain  Paths, outermost first; just the folder itself when nothing merges.
---@return string label
local function chain_of(entry, hide, hidden_in)
  local chain, label = { entry.path }, entry.name
  local current = entry
  -- a link is never merged: the line would hide that it is one
  while not current.is_link do
    local inner = service.list_sync(current.path)
    if not inner then break end
    local only = nil
    for _, child in ipairs(inner) do
      if not hide(child.name, child.path) then
        if only then
          only = nil
          break
        end
        only = child
      end
    end
    if not only or not only.is_dir or only.is_link then break end
    if hidden_in and hidden_in(current.path) then break end
    chain[#chain + 1] = only.path
    label = label .. "/" .. only.name
    current = only
  end
  return chain, label
end

---The nodes of one folder.
---@param entries Filetree.Fs.Entry[]
---@param opts Filetree.Files.Opts
---@return Filetree.Node[]
function M.nodes(entries, opts)
  local hide = opts.hide or function()
    return false
  end
  local visible = {}
  local dirs = 0
  for _, entry in ipairs(entries) do
    if not hide(entry.name, entry.path) then
      visible[#visible + 1] = entry
      if entry.is_dir then dirs = dirs + 1 end
    end
  end
  local group = opts.group_empty ~= false and dirs <= (opts.group_limit or 200)

  local ordered = sorted(visible, opts.sort or { kind = "name" }, opts.rank)
  local limit = opts.max_entries
  local cut = (limit and limit > 0 and #ordered > limit) and (#ordered - limit) or 0
  local keep = cut > 0 and opts.keep or nil
  local out = {}
  local kept = 0
  for i, entry in ipairs(ordered) do
    local past = cut > 0 and i > limit
    -- past the cut only what was asked for by name is still shown; without such an entry the loop
    -- ends here, as it always did
    if past and not (keep and next(keep)) then break end
    if not past or (keep and keep[entry.path]) then
      if past then kept = kept + 1 end
      out[#out + 1] = M.node(entry, opts, group, hide)
    end
  end
  cut = cut - kept
  if cut > 0 then
    out[#out + 1] = {
      -- `//` cannot occur in a normalized path, so the id never collides with an entry
      id = (opts.dir or "") .. "//more",
      label = ("… %d more (showing %d, native.max_entries)"):format(cut, limit + kept),
      kind = "more",
      -- which folder it counts for and how many entries it stands for: for a reader that makes
      -- something of the line (a hover that steps into the folder), not to be read off the id
      data = { dir = opts.dir, more = cut },
    }
  end
  return out
end

---The node of one entry.
---@param entry Filetree.Fs.Entry
---@param opts Filetree.Files.Opts
---@param group boolean  Merge a chain of folders that hold one folder each into one line.
---@param hide fun(name: string, path: string): boolean
---@return Filetree.Node
function M.node(entry, opts, group, hide)
  if entry.hidden then return M.hidden_node(entry, opts) end
  ---@type table
  local node = {
    id = entry.path,
    label = entry.name,
    kind = entry.is_dir and "dir" or "file",
    path = entry.path,
  }
  if entry.is_link then
    node.data = { is_link = true, link_to = entry.link_to, link_broken = entry.link_broken }
  end
  if entry.is_dir then
    node.children = opts.loader
    if group then
      local chain, label = chain_of(entry, hide, opts.hidden_in)
      if #chain > 1 then
        node.id, node.path, node.label = chain[#chain], chain[#chain], label
        node.data = vim.tbl_extend("force", node.data or {}, { chain = chain })
      end
    end
  end
  return node
end

---The node of an entry a sparse checkout leaves out. It has no `path`: there is no file, and whoever
---gets a path from the tree deletes, renames or copies what is there. What it is stands in `data.hidden`.
---@param entry Filetree.Fs.Entry
---@param opts Filetree.Files.Opts
---@return Filetree.Node
function M.hidden_node(entry, opts)
  return {
    -- like the id of "N more": no path is written this way, so nobody finds this node by a path
    id = entry.path .. "//hidden",
    label = entry.name,
    kind = "hidden",
    data = { hidden = entry.hidden, dir = entry.path, is_dir = entry.is_dir },
    children = entry.is_dir and opts.hidden_loader or nil,
  }
end

return M
