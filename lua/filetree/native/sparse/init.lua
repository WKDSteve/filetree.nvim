---@module 'filetree.native.sparse'
---@brief The paths a sparse checkout leaves out, so that the own tree can show them.
---@description
--- git knows them from its index: tracked, marked "skip worktree", and not on disk. One `git ls-files`
--- per work tree reads them, in the background; a tree lists what is on disk at once and gets the hidden
--- entries when the answer is there. Asked again only when the index or the rules were written.
---
--- A hidden entry is a node without a `path` (`filetree.native.source.files`), like the line "N more":
--- every feature works on paths, and none may take this one for a file that is there.
---
--- Key responsibilities:
--- - `entries(dir, on_disk)`: what is hidden in a folder, for its listing
--- - `under(path)`: how many files are hidden below a path
--- - `subscribe(fn)`: told when the hidden paths of a work tree are others than before
---
--- Without a sparse checkout no git is started (`filetree.native.sparse.repo`).

local list = require("filetree.native.fs.list")
local git = require("filetree.native.sparse.git")
local repos = require("filetree.native.sparse.repo")
local notify = require("filetree.util.notify").create("[filetree.sparse]")

local M = {}

---@class Filetree.Sparse.Opts
---@field enabled? boolean  Show what a sparse checkout leaves out (default true).
---@field icon? string  The glyph of a hidden entry (default: a crossed-out eye, "◌" without a Nerd Font).
---@field key? string|false  Checks out the folder under the cursor, after a question (default "gc"; false: no key, `:Filetree action sparse_checkout` stays).
---@field max_kb? integer  A file larger than this is not shown (default 1024).

---@type Filetree.Sparse.Opts
local DEFAULTS = { enabled = true, key = "gc", max_kb = 1024 }
---@type Filetree.Sparse.Opts
local options = vim.deepcopy(DEFAULTS)

---What is hidden in one folder: name -> the mode git has for a file, `true` for a folder.
---@alias Filetree.Sparse.Folder table<string, string|true>

---@class Filetree.Sparse.State
---@field repo Filetree.Sparse.Repo
---@field folders table<string, Filetree.Sparse.Folder>  By path from the top of the work tree, "" for the top.
---@field count integer  Hidden files.
---@field stamp string|nil  Of the index `folders` was read from.
---@field reading boolean
---@field failed string|nil  Why git could not say it.
---@field told boolean|nil  It was said that git takes too long; not again until it has answered.
---@field waiting (fun())[]  Called once the reading that is on its way, or the next one, has ended.

---@type table<string, Filetree.Sparse.State>  By the top of the work tree.
local states = {}
---@type table<fun(top: string), true>
local listeners = {}
--- Counts `reset` and `setup`: an answer from before belongs to nobody.
local generation = 0

---@param opts Filetree.Sparse.Opts|nil
function M.setup(opts)
  M.reset()
  options = vim.tbl_extend("force", vim.deepcopy(DEFAULTS), opts or {})
end

---@return Filetree.Sparse.Opts
function M.options()
  return options
end

---Forget everything that was read.
function M.reset()
  generation = generation + 1
  states = {}
end

---@param fn fun(top: string)
---@return fun() unsubscribe
function M.subscribe(fn)
  listeners[fn] = true
  return function()
    listeners[fn] = nil
  end
end

---Is every entry of `a` in `b`?
---@param a table<string, Filetree.Sparse.Folder>
---@param b table<string, Filetree.Sparse.Folder>
---@return boolean
local function within(a, b)
  for rel, folder in pairs(a) do
    local other = b[rel]
    if not other then return false end
    for name, mode in pairs(folder) do
      if other[name] ~= mode then return false end
    end
  end
  return true
end

---Takes the output of `git ls-files -t -s -z` as it arrives. Cut up here and not at the end: a large
---repository has tens of thousands of hidden paths, and a piece of the output costs a millisecond.
---@return fun(chunk: string) feed
---@return { folders: table<string, Filetree.Sparse.Folder>, count: integer } result
local function reader()
  local folders, rest = {}, ""
  local result = { folders = folders, count = 0 }
  local function folder(rel)
    local found = folders[rel]
    if found then return found end
    found = {}
    folders[rel] = found
    if rel ~= "" then
      local parent, name = rel:match("^(.*)/([^/]+)$")
      folder(parent or "")[name or rel] = true
    end
    return found
  end
  return function(chunk)
    rest = rest .. chunk
    local from = 1
    while true do
      local stop = rest:find("\0", from, true)
      if not stop then break end
      -- "S 100644 <object> 0\t<path>"; S is "skip worktree"
      if rest:byte(from) == 83 then
        local mode, path = rest:sub(from, stop - 1):match("^S (%d+) %x+ %d\t(.*)$")
        if path then
          local parent, name = path:match("^(.*)/([^/]+)$")
          folder(parent or "")[name or path] = mode
          result.count = result.count + 1
        end
      end
      from = stop + 1
    end
    rest = rest:sub(from)
  end,
    result
end

---@param state Filetree.Sparse.State
local function read(state)
  if state.reading then return end
  state.reading = true
  local asked, stamp = generation, repos.stamp(state.repo)
  local feed, result = reader()
  git.run(state.repo.top, { "ls-files", "-t", "-s", "-z" }, {
    stdout = function(_, chunk)
      if chunk then feed(chunk) end
    end,
  }, function(res)
    if asked ~= generation then return end
    state.reading = false
    if res.timed_out then
      -- nothing of it is shown, not what was read before either; and it is not asked again until git
      -- writes the index or the rules
      local had = next(state.folders) ~= nil
      state.stamp, state.failed, state.folders, state.count = stamp, res.stderr, {}, 0
      -- whoever waits for this answer says it
      if not state.told and #state.waiting == 0 then
        notify.warn(
          ("what the sparse checkout of %s leaves out is not shown: %s"):format(
            require("filetree.util.one_line")(state.repo.top),
            res.stderr
          )
        )
      end
      state.told = true
      for fn in pairs(had and listeners or {}) do
        fn(state.repo.top)
      end
      local waiting = state.waiting
      state.waiting = {}
      for _, fn in ipairs(waiting) do
        fn()
      end
      return
    end
    state.told = nil
    if repos.stamp(state.repo) ~= stamp then return read(state) end
    -- also after a failure: it would fail again for every folder that is listed
    state.stamp = stamp
    state.failed = not res.ok and (res.stderr ~= "" and res.stderr or "git ls-files failed") or nil
    local same = not res.ok
      or (result.count == state.count and within(result.folders, state.folders))
    if res.ok then
      state.folders, state.count = result.folders, result.count
    end
    if not same then
      for fn in pairs(listeners) do
        fn(state.repo.top)
      end
    end
    local waiting = state.waiting
    state.waiting = {}
    for _, fn in ipairs(waiting) do
      fn()
    end
  end)
end

---The state of the work tree `dir` lies in, nil when it has no sparse checkout. Starts git when what is
---known is out of date; the known is served until the answer is there.
---@param dir string  Normalized; need not exist.
---@return Filetree.Sparse.State|nil state
---@return string|nil rel  `dir` from the top of the work tree.
local function state_of(dir)
  if options.enabled == false then return nil end
  local repo = repos.find(dir)
  if not repo then return nil end
  if not repos.sparse(repo) then
    states[repo.top] = nil
    return nil
  end
  local state = states[repo.top]
  if not state or state.repo.git_dir ~= repo.git_dir then
    state = { repo = repo, folders = {}, count = 0, reading = false, waiting = {} }
    states[repo.top] = state
  end
  if state.stamp ~= repos.stamp(repo) then read(state) end
  return state, dir == repo.top and "" or dir:sub(#list.join(repo.top, "") + 1)
end

---What is hidden in a folder, as entries of its listing.
---@param dir string  Normalized; also a hidden folder.
---@param on_disk Filetree.Fs.Entry[]  What the folder has on disk: that is shown, whatever git says.
---@return Filetree.Fs.Entry[]
function M.entries(dir, on_disk)
  local state, rel = state_of(dir)
  local folder = state and state.folders[rel]
  if not state or not folder then return {} end
  local there = {}
  for _, entry in ipairs(on_disk) do
    there[entry.name] = true
  end
  local out = {}
  for name, mode in pairs(folder) do
    if not there[name] then
      out[#out + 1] = {
        name = name,
        path = list.join(dir, name),
        is_dir = mode == true,
        ---@type Filetree.Sparse.Entry
        hidden = {
          top = state.repo.top,
          rel = rel == "" and name or (rel .. "/" .. name),
          mode = mode ~= true and mode or nil,
        },
      }
    end
  end
  return out
end

---What is hidden directly in a folder. Only what is known.
---@param top string
---@param rel string
---@return Filetree.Sparse.Folder
function M.folder(top, rel)
  local state = states[top]
  return state and state.folders[rel] or {}
end

---Ask git again, whatever is known.
---@param top string
---@param cb fun()  On the main loop, when the answer is there.
function M.reread(top, cb)
  local state = states[top]
  if not state then return vim.schedule(cb) end
  state.waiting[#state.waiting + 1] = cb
  state.stamp = nil
  read(state)
end

---Call `cb` once what is known is what the index and the rules say now: at once when they were not
---written since, else when git has answered.
---@param top string
---@param cb fun()
function M.settled(top, cb)
  local state = states[top]
  if state and not state.reading and state.stamp == repos.stamp(state.repo) then return cb() end
  M.reread(top, cb)
end

---Why git could not say what is hidden there, the last time it was asked.
---@param top string
---@return string|nil
function M.failed(top)
  local state = states[top]
  return state and state.failed or nil
end

---Hidden files at or below a path. Only what is known; asks nobody.
---@param top string
---@param rel string
---@return integer
function M.under(top, rel)
  local state = states[top]
  if not state then return 0 end
  local function count(at)
    local n = 0
    for name, mode in pairs(state.folders[at] or {}) do
      n = n + (mode == true and count(at == "" and name or (at .. "/" .. name)) or 1)
    end
    return n
  end
  if state.folders[rel] then return count(rel) end
  local parent, name = rel:match("^(.*)/([^/]+)$")
  local mode = (state.folders[parent or ""] or {})[name or rel]
  return mode and 1 or 0
end

---@class Filetree.Sparse.Entry
---@field top string  The work tree.
---@field rel string  The path from its top.
---@field mode string|nil  The mode git has for it; nil for a folder.

---The work tree and the path in it of a folder that is on disk, when something is hidden in it.
---@param dir string  Normalized.
---@return Filetree.Sparse.Entry|nil
function M.partly(dir)
  local state, rel = state_of(dir)
  if not state or not state.folders[rel] then return nil end
  return {
    top = state.repo.top,
    rel = rel --[[@as string]],
  }
end

---@return { top: string, hidden: integer, failed: string|nil }[]  The sparse checkouts seen so far, for `:checkhealth`.
function M.status()
  local out = {}
  for top, state in pairs(states) do
    out[#out + 1] = { top = top, hidden = state.count, failed = state.failed }
  end
  table.sort(out, function(a, b)
    return a.top < b.top
  end)
  return out
end

---What is said when something is to be done with an entry that is not there.
---@param name string
---@return string
function M.sentence(name)
  local key = options.key
  return ("%s is not checked out (sparse checkout), so there is no file to work on. <CR> shows it%s"):format(
    require("filetree.util.one_line")(name),
    type(key) == "string" and key ~= "" and (", " .. key .. " checks its folder out") or ""
  )
end

return M
