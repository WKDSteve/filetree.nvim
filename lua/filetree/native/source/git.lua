---@module 'filetree.native.source.git'
---@brief The source `git`: the changed files of the repository the view's root lies in, grouped by state.
---@description
--- Written against the source contract only (`Filetree.Source`). The root answers lazily: one
--- `git status` (`lib.nvim.git.status_porcelain_async`, shared with the badges through
--- `filetree.util.git_status`), never blocking, and its answer as groups
--- `Conflicts`, `Staged`, `Changes`, `Untracked`. A file that is staged and changed again stands in
--- both groups, and so does one that `git rm --cached` took out of the index and left on disk (`Staged`
--- and `Untracked`; needs a lib.nvim that reports `index_code`). Every file node carries its absolute `path`.
---
--- Key responsibilities:
--- - `groups(map, repo, root)`: pure, a status map to group nodes (specs call it without a repository)
--- - `subscribe`: ask again after a write, on focus, after a file operation and when files came or went
---
--- A root outside a repository and a failed `git status` show one line that says so.
---
--- Actions on a changed file: `ga` stages it, `gu` takes it out of the index (plain `git`, through
--- `lib.nvim.git`); with gitsuite.nvim installed, `gd` shows its diff against HEAD and `gB` its blame.

local list = require("filetree.native.fs.list")
local path_util = require("filetree.util.path")
local shared = require("filetree.util.git_status")

local api = vim.api

local M = {}

---Something changed that git status would see (a git action from the view, a write, focus, files on
---disk): the next status, the view's or the badges', must be newer. Without a change since, an
---answer up to `FRESH_MS` old is reused (the badges', or the view's own when shown again).
local function mark_changed()
  shared.changed()
end

---@type { key: string, label: string }[]
local GROUPS = {
  { key = "conflicts", label = "Conflicts" },
  { key = "staged", label = "Staged" },
  { key = "changes", label = "Changes" },
  { key = "untracked", label = "Untracked" },
}

---@type table<string, string>  One letter of an XY code -> the status of the node.
local STATUS =
  { M = "modified", T = "modified", A = "added", D = "deleted", R = "renamed", C = "renamed" }

--- Worst first: what the head of a group and of the view add up to.
M.SEVERITY = { "conflict", "deleted", "modified", "renamed", "added", "untracked" }

---The groups one XY code puts a file in.
---@param code string  Two characters, e.g. " M", "MM", "??", "UU".
---@return { group: string, letter: string, status: string }[]
function M.classify(code)
  local x, y = code:sub(1, 1), code:sub(2, 2)
  if code:find("U", 1, true) or code == "AA" or code == "DD" then
    return { { group = "conflicts", letter = "!", status = "conflict" } }
  end
  if x == "?" then return { { group = "untracked", letter = "?", status = "untracked" } } end
  if x == "!" then return {} end
  local out = {}
  if x ~= " " and x ~= "" then
    out[#out + 1] = { group = "staged", letter = x, status = STATUS[x] or "modified" }
  end
  if y ~= " " and y ~= "" then
    out[#out + 1] = { group = "changes", letter = y, status = STATUS[y] or "modified" }
  end
  return out
end

---@param id string
---@param label string
---@return Filetree.Node
local function note(id, label)
  return { id = id, label = label, kind = "note" }
end

---The repository a directory lies in, found without a process.
---@param dir string
---@return string|nil
function M.repo_of(dir)
  local found = path_util.find_up({ ".git" }, dir)
  return found and list.norm(vim.fs.dirname(found)) or nil
end

---A status map as the nodes below the root: one group per state that has files, the files by name.
---@param map table<string, { code: string, orig_path?: string, index_code?: string }>  Paths relative to `repo`.
---@param repo string  Normalized root of the repository.
---@param root string  The root directory of the view; a file below it is named relative to it.
---@return Filetree.Node[]
function M.groups(map, repo, root)
  local prefix = list.join(root, "")
  ---@type table<string, Filetree.Node[]>
  local by_group = {}
  for rel, entry in pairs(map) do
    local path = list.norm(repo .. "/" .. rel)
    local label = (path:sub(1, #prefix) == prefix and #path > #prefix) and path:sub(#prefix + 1)
      or rel
    local function add(code)
      for _, state in ipairs(M.classify(code or "")) do
        by_group[state.group] = by_group[state.group] or {}
        table.insert(by_group[state.group], {
          id = ("git:%s:%s"):format(state.group, path),
          label = label,
          kind = "file",
          path = path,
          status = state.status,
          columns = { state.letter },
          data = { git = { group = state.group, code = code, orig_path = entry.orig_path } },
        })
      end
    end
    add(entry.code)
    -- `git rm --cached`: git lists the path twice, `D ` and `??`
    if entry.index_code then add(entry.index_code) end
  end
  local out = {}
  for _, group in ipairs(GROUPS) do
    local files = by_group[group.key]
    if files then
      table.sort(files, function(a, b)
        local la, lb = a.label:lower(), b.label:lower()
        if la ~= lb then return la < lb end
        return a.label < b.label
      end)
      out[#out + 1] = {
        id = "git:" .. group.key,
        label = group.label,
        kind = "group",
        open = true,
        columns = { tostring(#files) },
        children = files,
      }
    end
  end
  if #out == 0 then out[1] = note("git:clean", "nothing changed") end
  return out
end

---The git state of a node of this source.
---@param node Filetree.Node
---@return { group: string, code: string }|nil
local function state_of(node)
  local data = type(node.data) == "table" and node.data.git or nil
  return type(data) == "table" and data or nil
end

---Run one git command per file in the repository it lies in, then have the view read the status again.
---@param verb string  For the message.
---@param run fun(paths: string[], opts: table, on_done: fun(ok: boolean, err: string|nil))  A write of `lib.nvim.git`, which takes the paths literally.
---@param nodes Filetree.Node[]
---@param ctx table
local function run_on(verb, run, nodes, ctx)
  local notify = require("filetree.util.notify").create("[filetree.native]")
  local left = #nodes
  for _, node in ipairs(nodes) do
    -- both actions that come here need a `path`
    local path = node.path --[[@as string]]
    local repo = M.repo_of(list.parent(path) or path)
    run({ path }, { dir = repo }, function(done, err)
      if not done then
        notify.warn(("git %s %s: %s"):format(verb, node.label, vim.trim(err or "failed")))
      end
      left = left - 1
      if left == 0 then
        -- the index changed: the status the refresh asks for must be newer than this
        mark_changed()
        if ctx.tree and ctx.tree.refresh then ctx.tree:refresh() end
      end
    end)
  end
end

---@type table|false|nil  gitsuite's modules, false when it is not installed, nil before the first look.
local gitsuite = nil

---gitsuite.nvim's diff and blame, when it is installed. Looked up once: with a lazy-loading plugin
---manager the first look loads the plugin.
---@return { diff: table, blame: table }|nil
local function suite()
  if gitsuite == nil then
    local ok_diff, diff = pcall(require, "gitsuite.features.diff")
    local ok_blame, blame = pcall(require, "gitsuite.features.blame")
    gitsuite = (ok_diff and ok_blame) and { diff = diff, blame = blame } or false
  end
  return gitsuite or nil
end

---Forget whether gitsuite.nvim is there (specs).
function M._forget_gitsuite()
  gitsuite = nil
end

---Open the file of a node in an editor window and call `fn` there: gitsuite acts on the current buffer.
---@param node Filetree.Node
---@param ctx table
---@param fn fun()
local function in_editor(node, ctx, fn)
  -- the file alone, whatever else the node carries in `data`
  local file = { id = node.id, label = node.label, path = node.path }
  if require("filetree.native").open_node(ctx.tree, file, "edit") then fn() end
end

---@return Filetree.Action[]
local function actions()
  return {
    {
      name = "git.stage",
      key = "ga",
      desc = "Stage the file",
      needs = { "path" },
      mutates = true,
      when = function(node)
        local state = state_of(node)
        return state ~= nil and state.group ~= "staged"
      end,
      run = function(nodes, ctx)
        run_on("add", require("lib.nvim.git").stage_async, nodes, ctx)
      end,
    },
    {
      name = "git.unstage",
      key = "gu",
      desc = "Take the file out of the index (the change itself stays)",
      needs = { "path" },
      mutates = true,
      when = function(node)
        local state = state_of(node)
        return state ~= nil and state.group == "staged"
      end,
      run = function(nodes, ctx)
        run_on("reset", require("lib.nvim.git").unstage_async, nodes, ctx)
      end,
    },
    {
      name = "git.diff",
      key = "gd",
      desc = "Show the diff of the file against HEAD (gitsuite.nvim)",
      needs = { "file" },
      when = function(node)
        return state_of(node) ~= nil and suite() ~= nil
      end,
      run = function(nodes, ctx)
        in_editor(nodes[1], ctx, function()
          suite().diff.head()
        end)
      end,
    },
    {
      name = "git.blame",
      key = "gB",
      desc = "Show who changed the lines of the file (gitsuite.nvim)",
      needs = { "file" },
      when = function(node)
        return state_of(node) ~= nil and suite() ~= nil
      end,
      run = function(nodes, ctx)
        in_editor(nodes[1], ctx, function()
          suite().blame.full()
        end)
      end,
    },
  }
end

local subscriptions = 0

---@return Filetree.Source
function M.source()
  return {
    name = "git",
    actions = actions(),
    title = "Git",
    -- the tab of its view in the bar of the tree (a Nerd Font glyph)
    icon = "\u{e725}",
    severity = M.SEVERITY,
    available = function()
      if vim.fn.executable("git") == 1 then return true end
      return false, "git is not on PATH"
    end,
    root = function(ctx)
      return {
        id = "git:root",
        label = "Git",
        children = function(_, cb)
          local repo = M.repo_of(ctx.root)
          if not repo then
            cb({ note("git:none", "not a git repository") })
            return
          end
          shared.status({ dir = repo }, nil, function(map, err)
            if not map then
              cb({ note("git:failed", "git status failed: " .. tostring(err or "unknown")) })
              return
            end
            cb(M.groups(map, repo, ctx.root))
          end)
        end,
      }
    end,
    subscribe = function(_, emit)
      subscriptions = subscriptions + 1
      local group = api.nvim_create_augroup("filetree_source_git_" .. subscriptions, {})
      local alive = true
      local debounce = require("lib.nvim.debounce").new(function()
        if alive then emit.reset() end
      end, 200)
      api.nvim_create_autocmd({ "BufWritePost", "FocusGained" }, {
        group = group,
        desc = "[filetree] The git view asks for the status again",
        callback = function()
          mark_changed()
          debounce.call()
        end,
      })
      api.nvim_create_autocmd("User", {
        group = group,
        pattern = {
          "FiletreeChanged",
          "GitsuiteBranchSwitched",
          "GitsuiteConflictsResolved",
          "GitsuiteStatusChanged",
        },
        desc = "[filetree] The git view asks for the status again",
        callback = function()
          mark_changed()
          debounce.call()
        end,
      })
      api.nvim_create_autocmd("User", {
        group = group,
        pattern = "FiletreeFsChanged",
        desc = "[filetree] The git view asks for the status again when files came or went",
        callback = function(ev)
          for _, dir in ipairs((ev.data and ev.data.dirs) or {}) do
            -- `git status` may write the index itself: answering that with another one would never end
            if not (dir .. "/"):find("/.git/", 1, true) then
              mark_changed()
              debounce.call()
              return
            end
          end
        end,
      })
      return function()
        alive = false
        debounce.cancel()
        pcall(api.nvim_del_augroup_by_id, group)
      end
    end,
  }
end

return M
