---@module 'filetree.refs.delete_scope'
--- Where to look before something is offered for deletion. A rename or a listing searches the nearest
--- project, but a file of a package inside a larger project can be used from outside that package, and
--- "nothing refers to it" must hold for all of it: the folders that hold a root marker, up to the
--- topmost one (a git repository counts as one). The home folder, the folders above it and drive roots
--- do not: a stray marker there would make everything one project. With no such folder at all there
--- is no project, and nothing is offered: a file one level up could use what looks unused.

local pathutil = require("filetree.refs.pathutil")
local ftpath = require("filetree.util.path")
local notify = require("filetree.util.notify").create("[filetree.refs]")

local uv = vim.uv or vim.loop

local M = {}

---@param dir string
---@param home string
---@return boolean
local function past_the_limit(dir, home)
  if ftpath.parent(dir) == dir then return true end
  return home ~= "" and (pathutil.same(dir, home) or pathutil.under(home, dir))
end

---`dirs` and every folder above them, up to the limit.
---@param dirs string[]
---@return string[]
local function ancestors(dirs)
  local home = uv.os_homedir() or ""
  local out, seen = {}, {}
  for _, start in ipairs(dirs) do
    local dir = pathutil.abs(start)
    while not seen[dir] and not past_the_limit(dir, home) do
      seen[dir] = true
      out[#out + 1] = dir
      dir = ftpath.parent(dir)
    end
  end
  return out
end

---Run `cb(chain)` with the folders at and above `dirs` that hold a root marker, once it is certain:
---at once unless a folder is slow. `cb(nil)`: a folder has not answered, so the widest project is
---unknown and nothing may be offered. With `refs.scan.root = "cwd"` the chain is empty: the cwd is
---what was configured.
---@param dirs string[]  Folders.
---@param cb fun(chain: string[]?)
---@param waiting? string  Said when the answer does not come at once.
function M.run(dirs, cb, waiting)
  local cfg = require("filetree.refs").config()
  if cfg.scan and cfg.scan.root == "cwd" then return cb({}) end
  local all = ancestors(dirs)

  ---@param marked table<string, boolean>
  local function chain(marked)
    local out = {}
    for _, dir in ipairs(all) do
      if marked[dir] or uv.fs_stat(dir .. "/.git") then out[#out + 1] = dir end
    end
    return out
  end

  local ok, project_root = require("filetree.features").load("project_root")
  if not ok or not project_root or type(project_root.settle_marked) ~= "function" then
    return cb(chain({}))
  end
  local answered = false
  project_root.settle_marked(all, function(known, marked)
    answered = true
    cb(known and chain(marked) or nil)
  end)
  if waiting and not answered then notify.info(waiting) end
end

---The outermost of `candidates` that holds `dir`; nil when none does.
---@param dir string
---@param candidates string[]
---@return string?
function M.outermost(dir, candidates)
  local best
  for _, candidate in ipairs(candidates) do
    if
      pathutil.under(dir, candidate)
      and (not best or #pathutil.abs(candidate) < #pathutil.abs(best))
    then
      best = candidate
    end
  end
  return best
end

---Whether one of `dirs` lies in no marked folder, so that no project says where its users can be.
---Never with `refs.scan.root = "cwd"`: the folder to search is then the one that was configured.
---@param dirs string[]
---@param chain string[]  What `run` answered for them.
---@return boolean
function M.unprojected(dirs, chain)
  local cfg = require("filetree.refs").config()
  if cfg.scan and cfg.scan.root == "cwd" then return false end
  for _, dir in ipairs(dirs) do
    if not M.outermost(dir, chain) then return true end
  end
  return false
end

---The reason given when `unprojected` holds.
---@param root string  The folder that was searched.
---@return string
function M.no_project_text(root)
  return "no project found, searched only in " .. root
end

return M
