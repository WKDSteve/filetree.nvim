---@module 'filetree.native.sparse.checkout'
---@brief Check a folder out again that a sparse checkout leaves out: `git sparse-checkout add`, after a question.
---@description
--- What `add` does depends on the mode:
---
---   cone      takes folders. Everything below the folder comes back, and the files that lie directly in
---             the folders above it. git writes the rules anew: the folders are the ones before plus this
---             one.
---   non-cone  takes patterns, not names: `a*b` would be every folder that fits. The name is masked and
---             added behind the rules there are, in their order. A rule for something inside the
---             folder still counts, so a part may stay hidden; that is said.
---
--- In both, git leaves comments in the rules file out when it writes it.
---
--- git does not overwrite a file that is in the way. But it drops the mark "left out" from what it could
--- not write, and those files count as deleted from then on, one `commit -a` away from being it. So
--- nothing is started while something is in the way.

local git = require("filetree.native.sparse.git")
local list = require("filetree.native.fs.list")
local repos = require("filetree.native.sparse.repo")
local notify = require("filetree.util.notify").create("[filetree.sparse]")
local one_line = require("filetree.util.one_line")

local uv = vim.uv

local M = {}

local YES = "Yes, check out"

---@type table<string, true>  Work trees a checkout runs in.
local busy = {}

---@param path string
---@return string
local function mask(path)
  return (path:gsub("[\\*?%[]", "\\%0"))
end

---What `git sparse-checkout add` gets for a path, or why it cannot get one.
---@param rel string  From the top of the work tree.
---@param is_dir boolean
---@param cone boolean
---@return string[]|nil args
---@return string|nil why
function M.arguments(rel, is_dir, cone)
  -- a rule is a line of a file
  if rel:find("[\r\n]") then return nil, "its name has a line break, which no rule can hold" end
  if cone then
    if vim.trim(rel) ~= rel then
      return nil, "git drops a blank at the start or end of a name in cone mode"
    end
    local args = { "sparse-checkout", "add" }
    -- git takes these for a pattern given by mistake, and it is a folder; older ones do not know the flag
    if rel:find("[\\*?%[%]]") or rel:sub(1, 1) == "!" then args[#args + 1] = "--skip-checks" end
    return vim.list_extend(args, { "--", rel }), nil
  end
  local pattern = "/" .. mask(rel) .. (is_dir and "/" or "")
  -- blanks at the end of a rule do not count unless masked
  pattern = pattern:gsub("([ \t]+)$", function(blanks)
    return (blanks:gsub(".", "\\%0"))
  end)
  return { "sparse-checkout", "add", "--", pattern }, nil
end

---The first thing on disk where git would have to write something else.
---@param entry Filetree.Sparse.Entry
---@param cone boolean
---@return string|nil path
function M.in_the_way(entry, cone)
  local sparse = require("filetree.native.sparse")
  local function stat(rel)
    return uv.fs_lstat(rel == "" and entry.top or list.join(entry.top, rel))
  end
  ---@param rel string  A folder that is on disk.
  ---@param deep boolean
  ---@return string|nil
  local function look(rel, deep)
    for name, mode in pairs(sparse.folder(entry.top, rel)) do
      local at = rel == "" and name or (rel .. "/" .. name)
      local there = stat(at)
      if there and mode ~= true then return at end
      if there and deep then
        if there.type ~= "directory" then return at end
        local found = look(at, true)
        if found then return found end
      end
    end
    return nil
  end
  local above = ""
  for part in entry.rel:gmatch("[^/]+") do
    if cone then
      local found = look(above, false)
      if found then return found end
    end
    above = above == "" and part or (above .. "/" .. part)
    local there = stat(above)
    if not there then return nil end
    -- also a link: git does not write through it
    if there.type ~= "directory" then return above end
  end
  return look(entry.rel, true)
end

---@param repo Filetree.Sparse.Repo
---@return integer  Comment lines in the rules.
local function comments(repo)
  local n = 0
  local file = io.open(list.join(repo.git_dir, "info/sparse-checkout"), "rb")
  if not file then return 0 end
  for line in file:lines() do
    if line:sub(1, 1) == "#" then n = n + 1 end
  end
  file:close()
  return n
end

---@param entry Filetree.Sparse.Entry
---@param is_dir boolean
---@param args string[]
---@param before integer  Files hidden there now.
local function run(entry, is_dir, args, before)
  local sparse = require("filetree.native.sparse")
  local name = one_line(entry.rel)
  busy[entry.top] = true
  local slow = vim.defer_fn(function()
    notify.info(("still checking out %s …"):format(name))
  end, M.SLOW_MS)
  git.run(entry.top, args, { online = true }, function(res)
    if not slow:is_closing() then slow:close() end
    -- also after a failure: git may have come half the way
    sparse.reread(entry.top, function()
      busy[entry.top] = nil
      if not res.ok then
        return notify.error(("%s was not checked out: %s"):format(name, one_line(res.stderr)))
      end
      local unread = sparse.failed(entry.top)
      if unread then
        return notify.warn(
          ("%s: git added it, but what is still left out is not known: %s"):format(name, unread)
        )
      end
      local left = sparse.under(entry.top, entry.rel)
      if res.stderr ~= "" then notify.warn("git: " .. one_line(res.stderr)) end
      if left > 0 then
        notify.warn(
          ("%s: %d file(s) checked out, %d still left out by another rule (git sparse-checkout list)"):format(
            name,
            math.max(before - left, 0),
            left
          )
        )
      else
        notify.info(("%s%s: %d file(s) checked out"):format(name, is_dir and "/" or "", before))
      end
    end)
  end)
end

---After this long a checkout that still runs gets a message (ms).
M.SLOW_MS = 2000

---Ask, and check out. For a hidden file it is the folder it lies in; at the top, where there is none
---but everything, the file itself.
---@param entry Filetree.Sparse.Entry
---@param is_dir boolean
function M.ask(entry, is_dir)
  local sparse = require("filetree.native.sparse")
  if not is_dir then
    local parent = entry.rel:match("^(.*)/[^/]+$")
    if parent then
      entry, is_dir = { top = entry.top, rel = parent }, true
    end
  end
  local name = one_line(entry.rel) .. (is_dir and "/" or "")
  local function refuse(why)
    notify.warn(("%s was not checked out: %s"):format(name, why))
  end
  if entry.rel == "" then
    return refuse("that is the whole repository (git sparse-checkout disable)")
  end
  if #vim.api.nvim_list_uis() == 0 then return refuse("nobody is there to ask") end
  if busy[entry.top] then return refuse("another checkout is still running") end

  local function ask(res)
    -- without the mode the name could be taken for a pattern
    if res.timed_out then return refuse(res.stderr) end
    local cone = res.ok and vim.trim(res.stdout) == "true"
    local args, why = M.arguments(entry.rel, is_dir, cone)
    if not args then return refuse(why) end
    local function blocked()
      local path = M.in_the_way(entry, cone)
      if path then refuse(("%s is in the way. Move it first"):format(one_line(path))) end
      return path ~= nil
    end
    if blocked() then return end
    local unread = sparse.failed(entry.top)
    if unread then return refuse(unread) end
    local before = sparse.under(entry.top, entry.rel)
    if before == 0 then return refuse("nothing is left out there any more") end
    local repo = repos.find(entry.top)
    local text = { ("Check out %s? %d file(s) are left out there."):format(name, before) }
    if cone then
      text[#text + 1] = "The files directly in the folders above it come back, too."
    else
      text[#text + 1] = ("Adds the rule %s behind the ones there are."):format(
        one_line(args[#args])
      )
    end
    local lost = repo and comments(repo) or 0
    if lost > 0 then
      text[#text + 1] = ("git removes the %d comment line(s) from the rules."):format(lost)
    end
    require("lib.nvim.ui.dialog").ask({
      title = " Sparse checkout ",
      question = table.concat(text, "\n"),
      -- the letters are y and c: with "Check out" the c of Cancel would be the yes
      choices = { YES, "Cancel" },
      default = 2,
      on_answer = function(choice)
        if choice ~= YES then return end
        -- the question may have been open for long
        sparse.settled(entry.top, function()
          if busy[entry.top] then return refuse("another checkout is still running") end
          local late = sparse.failed(entry.top)
          if late then return refuse(late) end
          if blocked() then return end
          run(entry, is_dir, args, sparse.under(entry.top, entry.rel))
        end)
      end,
    })
  end
  -- git may have written the rules a moment ago
  sparse.settled(entry.top, function()
    git.run(entry.top, { "config", "--type=bool", "--get", "core.sparseCheckoutCone" }, nil, ask)
  end)
end

return M
