---@module 'filetree.features.system.shell_run'
---@brief Run a shell command in the node's directory from the tree buffer.
---@description
--- Binds a key (default `i`) in the tree buffer.  On activation:
---
---   1. Resolves the directory of the node under the cursor (or cwd if none).
---   2. Prompts for a shell command via vim.ui.input.
---   3. Runs the command in a split terminal via `termopen(cmd, { cwd = dir })`
---      — cwd is set natively (shell-agnostic; no `cd … &&`). The terminal
---      window closes automatically when the command exits 0 (`on_exit`).
---
--- The terminal approach gives the user live output, coloured output, and
--- interactive input (password prompts, confirm dialogs) without blocking
--- Neovim's event loop.
---
--- Config:
---   enabled      boolean
---   keymap       string?   Key in tree buffer (default "i").
---   close_on_ok  boolean   Auto-close terminal when command exits 0 (default true).
---   split        string?   Split direction: "split" | "vsplit" (default "split").
---   height       integer?  Terminal height in lines when split="split" (default 12).

local notify = require("filetree.util.notify").create("[filetree.shell_run]")
local path = require("filetree.util.path")
local bind = require("filetree.util.bind")

local M = {}

---Option schema (see `filetree.config.schema`): exactly what
---`features.shell_run` accepts. Keep it in step with the keys this module reads;
---`TESTS/config_schema.lua` fails when it drifts.
---@type FiletreeSchema
M.SCHEMA = {
  keymap = "keymap",
  close_on_ok = "boolean",
  split = { "string", enum = { "split", "vsplit" } },
  height = { "number", min = 1 },
}

-- ── Helpers ───────────────────────────────────────────────────────────────────

---Return the directory to use: node dir if available, else cwd.
---@param adapter FiletreeAdapter
---@return string
local function resolve_dir(adapter)
  local node = adapter.get_current_node and adapter.get_current_node()
  if node and node.path and node.path ~= "" then return path.ensure_dir(node.path) end
  return vim.fn.getcwd()
end

---Open a terminal window running `cmd` with cwd set to `dir`.
---@param dir          string
---@param cmd          string
---@param close_on_ok  boolean
---@param split        string   "split" | "vsplit"
---@param height       integer
local function run_in_terminal(dir, cmd, close_on_ok, split, height)
  -- Open an empty split, then run the command with cwd set natively. No manual
  -- `cd … && …` — that was shell-specific (`&&` breaks on older PowerShell);
  -- termopen's `cwd` is shell-agnostic (cmd, PowerShell, bash, zsh, …).
  local open_cmd = split == "vsplit" and "vsplit | enew" or (height .. "split | enew")
  local ok, err = pcall(function()
    vim.cmd(open_cmd)
  end)
  if not ok then
    notify.warn("Could not open terminal split: " .. tostring(err))
    return
  end

  local term_buf = vim.api.nvim_get_current_buf()
  local job_opts = {
    cwd = dir,
    on_exit = function(_, code)
      if close_on_ok and code == 0 then
        pcall(vim.api.nvim_buf_delete, term_buf, { force = true })
      end
    end,
  }
  -- `termopen()` is deprecated since 0.11, where jobstart's `term = true` does
  -- the same thing. The README promises 0.10, so the old call stays for
  -- anything older -- suppressed there because the deprecation is the point.
  local job
  if vim.fn.has("nvim-0.11") == 1 then
    job = vim.fn.jobstart(cmd, vim.tbl_extend("force", job_opts, { term = true }))
  else
    ---@diagnostic disable-next-line: deprecated
    job = vim.fn.termopen(cmd, job_opts)
  end
  if not job or job <= 0 then notify.warn("Could not run command: " .. cmd) end
end

-- ── Setup ─────────────────────────────────────────────────────────────────────

---@type FiletreeAdapter?
local _adapter = nil
---@type table
local _opts = {}

---Prompt for a shell command and run it in the node directory.
function M.run()
  local adapter = _adapter
  if not adapter then return end
  if require("filetree.util.hidden_entry").refuse(adapter) then return end
  local dir = resolve_dir(adapter)
  local prompt = "$ (" .. vim.fn.fnamemodify(dir, ":~") .. ") "
  require("ui.kit").input({
    title = prompt,
    on_submit = function(cmd)
      if not cmd or cmd == "" then return end
      run_in_terminal(dir, cmd, _opts.close_on_ok, _opts.split, _opts.height)
    end,
  })
end

---@param config FiletreeShellRunConfig
---@param adapter FiletreeAdapter
function M.setup(config, adapter)
  if not config.enabled then return end

  _adapter = adapter
  _opts = {
    close_on_ok = config.close_on_ok ~= false, -- default true
    split = config.split or "split",
    height = config.height or 12,
  }

  bind.bind("shell_run", config, {
    {
      name = "run",
      field = "keymap",
      default = "i",
      rhs = M.run,
      desc = "run shell command in node directory",
    },
  })
end

function M.teardown() end

return M
