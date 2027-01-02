---@module 'filetree.native.sparse.git'
---@brief Run git for the hidden paths of a sparse checkout: asynchronous, and nothing else is started.
---@description
--- A repository can name programs in its config, and git starts them: a file system monitor, filters,
--- `textconv`, a transport for a blob a partial clone does not have. Looking at a tree must not. The
--- commands used here for looking (`ls-files`, `ls-tree`, `cat-file blob`) know no filters and no
--- `textconv`; the rest is switched off below.

local M = {}

---Never a question on a terminal nobody sees, no lock that is in the way of the user's own git.
local ENV = { GIT_TERMINAL_PROMPT = "0", GIT_OPTIONAL_LOCKS = "0" }
---Looking reads what is there: no transport, so nothing is fetched (`GIT_NO_LAZY_FETCH` is git 2.45).
local OFFLINE = { GIT_NO_LAZY_FETCH = "1", GIT_ALLOW_PROTOCOL = "none" }
---Where the repository is comes from `-C`: an editor git started (a commit message) has these set.
local INHERITED = {
  "GIT_DIR",
  "GIT_WORK_TREE",
  "GIT_INDEX_FILE",
  "GIT_COMMON_DIR",
  "GIT_PREFIX",
  "GIT_OBJECT_DIRECTORY",
  "GIT_NAMESPACE",
  -- they contradict the literal names below, which git refuses
  "GIT_GLOB_PATHSPECS",
  "GIT_NOGLOB_PATHSPECS",
  "GIT_ICASE_PATHSPECS",
}

--- How many were started. For specs: a tree without a sparse checkout starts none.
M.stats = { runs = 0 }

--- How long a git that only looks may take, ms. One that is allowed online writes the work tree and
--- has no limit: killed half way it would leave half a checkout and a lock behind.
M.TIMEOUT_MS = 10000

---@class Filetree.Sparse.GitOpts
---@field online? boolean  May fetch what a partial clone lacks, and run the filters of a checkout.
---@field stdout? fun(err: string|nil, chunk: string|nil)  Gets the output as it arrives; it is not collected then.

---@class Filetree.Sparse.GitResult
---@field ok boolean
---@field stdout string
---@field stderr string
---@field timed_out boolean|nil  It was killed after `TIMEOUT_MS`; what it had said is dropped.

---@param top string  The work tree.
---@param args string[]
---@param opts Filetree.Sparse.GitOpts|nil
---@param cb fun(res: Filetree.Sparse.GitResult)  Once, on the main loop, never before the call has returned.
---@return vim.SystemObj|nil
function M.run(top, args, opts, cb)
  opts = opts or {}
  local argv = { "git", "-C", top, "--literal-pathspecs", "-c", "core.fsmonitor=false" }
  vim.list_extend(argv, args)
  local env = vim.fn.environ()
  for _, name in ipairs(INHERITED) do
    env[name] = nil
  end
  env = vim.tbl_extend("force", env, ENV, opts.online and {} or OFFLINE)
  M.stats.runs = M.stats.runs + 1
  local answered, timer = false, nil
  ---@param res Filetree.Sparse.GitResult
  local function answer(res)
    if answered then return end
    answered = true
    if timer and not timer:is_closing() then timer:close() end
    vim.schedule(function()
      cb(res)
    end)
  end
  argv = require("filetree.util.start_argv")(argv)
  local ok, obj = pcall(vim.system, argv, {
    env = env,
    clear_env = true,
    stdout = opts.stdout,
  }, function(res)
    answer({
      -- a git a signal ended has `code` 0 and said only a part
      ok = res.code == 0 and (res.signal or 0) == 0,
      stdout = res.stdout or "",
      stderr = vim.trim(res.stderr or ""),
    })
  end)
  if not ok then
    answer({ ok = false, stdout = "", stderr = require("filetree.util.start_text").text(obj) })
    return nil
  end
  local child = obj --[[@as vim.SystemObj]]
  local limit = not opts.online and M.TIMEOUT_MS or nil
  if limit then
    -- a timer of its own, not `vim.system`'s: that one answers only when the pipes are closed, and a
    -- child of git may hold them open
    timer = vim.defer_fn(function()
      if answered then return end
      pcall(child.kill, child, 9)
      answer({
        ok = false,
        stdout = "",
        stderr = ("git did not answer within %g s"):format(limit / 1000),
        timed_out = true,
      })
    end, limit)
  end
  return child
end

return M
