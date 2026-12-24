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

---@class Filetree.Sparse.GitOpts
---@field online? boolean  May fetch what a partial clone lacks, and run the filters of a checkout.
---@field stdout? fun(err: string|nil, chunk: string|nil)  Gets the output as it arrives; it is not collected then.

---@param top string  The work tree.
---@param args string[]
---@param opts Filetree.Sparse.GitOpts|nil
---@param cb fun(res: { ok: boolean, stdout: string, stderr: string })  On the main loop, never before the call has returned.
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
  local ok, obj = pcall(vim.system, argv, {
    env = env,
    clear_env = true,
    stdout = opts.stdout,
  }, function(res)
    vim.schedule(function()
      cb({
        -- a git a signal ended has `code` 0 and said only a part
        ok = res.code == 0 and (res.signal or 0) == 0,
        stdout = res.stdout or "",
        stderr = vim.trim(res.stderr or ""),
      })
    end)
  end)
  if ok then return obj end
  vim.schedule(function()
    cb({ ok = false, stdout = "", stderr = tostring(obj) })
  end)
  return nil
end

return M
