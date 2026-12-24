---@module 'filetree.native.sparse.repo'
---@brief Which repository a folder is in, and whether that one uses a sparse checkout. Without git.
---@description
--- A tree asks this for every folder it lists, in every repository and outside of one. So nothing here
--- starts a program: it looks for `.git` on the way up and reads git's own small files. Only a work
--- tree whose sparse checkout is on makes `filetree.native.sparse` ask git.
---
--- Key responsibilities:
--- - `find(dir)`: the work tree a folder lies in (a linked worktree and a submodule are their own)
--- - `sparse(repo)`: is its sparse checkout on
--- - `stamp(repo)`: changes when the hidden paths may have changed

local list = require("filetree.native.fs.list")

local uv = vim.uv

local M = {}

---@class Filetree.Sparse.Repo
---@field top string  The root of the work tree, normalized.
---@field git_dir string  Its git directory: `.git`, or the one a `.git` file names (worktree, submodule).
---@field common string  The git directory the worktrees share.

---@param path string
---@return string|nil
local function read(path)
  local fd = uv.fs_open(path, "r", 0)
  if not fd then return nil end
  local stat = uv.fs_fstat(fd)
  local text = stat and stat.type == "file" and uv.fs_read(fd, stat.size, 0) or nil
  uv.fs_close(fd)
  return text
end

---`path` as git wrote it into one of its files, seen from `base`.
---@param base string
---@param path string
---@return string
local function resolve(base, path)
  local absolute = path:match("^/") or path:match("^%a:[/\\]")
  -- `list.norm` does not resolve `..`, which is what these files are full of
  return list.norm(
    vim.fs.normalize(absolute and path or list.join(base, path), { expand_env = false })
  )
end

---The work tree `dir` lies in, nil outside of one. `dir` need not exist.
---@param dir string  Normalized.
---@return Filetree.Sparse.Repo|nil
function M.find(dir)
  local at = dir ---@type string|nil
  while at do
    local dot = list.join(at, ".git")
    local stat = uv.fs_stat(dot)
    if stat then
      local git_dir = dot
      if stat.type ~= "directory" then
        local named = (read(dot) or ""):match("^gitdir: ([^\r\n]+)")
        if not named then return nil end
        git_dir = resolve(at, named)
      end
      local common = (read(list.join(git_dir, "commondir")) or ""):match("^[^\r\n]+")
      return { top = at, git_dir = git_dir, common = common and resolve(git_dir, common) or git_dir }
    end
    at = list.parent(at)
  end
  return nil
end

---The last value of `core.sparseCheckout` in a config file; nil when it says nothing.
---@param text string|nil
---@return boolean|nil
local function configured(text)
  local on, core = nil, false
  for line in (text or ""):gmatch("[^\r\n]+") do
    local section = line:match("^%s*%[([^%]]*)%]")
    if section then
      core = section:lower() == "core"
      line = line:gsub("^%s*%[[^%]]*%]", "")
    end
    local key, value = line:match("^%s*([%w-]+)%s*=?%s*([^#;]*)")
    if core and key and key:lower() == "sparsecheckout" then
      value = vim.trim(value):gsub('"', ""):lower()
      -- a key without a value is true for git
      on = value == "true" or value == "yes" or value == "on" or value == "1" or not line:find("=")
    end
  end
  return on
end

---Is the sparse checkout of this work tree on? The rules alone do not say so: git leaves the file when
---it is switched off.
---@param repo Filetree.Sparse.Repo
---@return boolean
function M.sparse(repo)
  if not uv.fs_stat(list.join(repo.git_dir, "info/sparse-checkout")) then return false end
  local own = configured(read(list.join(repo.git_dir, "config.worktree")))
  if own ~= nil then return own end
  return configured(read(list.join(repo.common, "config"))) == true
end

---@param repo Filetree.Sparse.Repo
---@return string  Another one whenever the rules or the index were written.
function M.stamp(repo)
  local out = {}
  for _, name in ipairs({ "index", "info/sparse-checkout" }) do
    local s = uv.fs_stat(list.join(repo.git_dir, name))
    out[#out + 1] = s and ("%d.%d.%d.%d"):format(s.mtime.sec, s.mtime.nsec, s.size, s.ino) or "-"
  end
  return table.concat(out, " ")
end

return M
