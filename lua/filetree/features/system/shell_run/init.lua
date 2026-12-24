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

---Where the command was asked for: the prompt stays open while another window is entered.
---@class FiletreeShellRunAsked
---@field tab integer
---@field win integer
---@field buf integer

---The tab page the command was asked in: the one the asking window is in now, else the one it was asked in. Nil when
---neither is there any more.
---@param asked FiletreeShellRunAsked
---@return integer?
local function asking_tab(asked)
  if vim.api.nvim_win_is_valid(asked.win) then return vim.api.nvim_win_get_tabpage(asked.win) end
  if vim.api.nvim_tabpage_is_valid(asked.tab) then return asked.tab end
  return nil
end

---An empty split beside the window `asked`, without the focus: whoever answered from another window stays there. At the
---edge of the asking tab page when that window is closed, shows another buffer or cannot be split.
---@param asked FiletreeShellRunAsked
---@param split string  "split" | "vsplit"
---@param height integer
---@param tab integer  `asking_tab(asked)`
---@return integer winid
local function open_beside(asked, split, height, tab)
  local api = vim.api
  local config = split == "vsplit" and { split = vim.o.splitright and "right" or "left" }
    or { split = vim.o.splitbelow and "below" or "above", height = height }
  local buf = api.nvim_create_buf(true, false)
  if api.nvim_win_is_valid(asked.win) and api.nvim_win_get_buf(asked.win) == asked.buf then
    -- raises when the window is too small to be split
    local ok, win =
      pcall(api.nvim_open_win, buf, false, vim.tbl_extend("force", config, { win = asked.win }))
    if ok then return win end
  end
  -- `win = -1` is the edge of the current tab page, so it has to be the asking one for the call
  local function at_edge()
    return api.nvim_open_win(buf, false, vim.tbl_extend("force", config, { win = -1 }))
  end
  if tab == api.nvim_get_current_tabpage() then return at_edge() end
  return api.nvim_win_call(api.nvim_tabpage_get_win(tab), at_edge)
end

---Open a terminal window running `cmd` with cwd set to `dir`.
---@param dir          string
---@param cmd          string
---@param close_on_ok  boolean
---@param split        string   "split" | "vsplit"
---@param height       integer
---@param asked        FiletreeShellRunAsked
local function run_in_terminal(dir, cmd, close_on_ok, split, height, asked)
  -- Open an empty split, then run the command with cwd set natively. No manual
  -- `cd … && …` — that was shell-specific (`&&` breaks on older PowerShell);
  -- termopen's `cwd` is shell-agnostic (cmd, PowerShell, bash, zsh, …).
  local open_cmd = split == "vsplit" and "vsplit | enew" or (height .. "split | enew")
  local here = vim.api.nvim_get_current_win() == asked.win
    and vim.api.nvim_get_current_buf() == asked.buf
  local tab = asking_tab(asked)
  if not tab then
    notify.warn("Command not run, the tab page it was asked in is closed: " .. cmd)
    return
  end
  local term_win
  local ok, err = pcall(function()
    if here then
      vim.cmd(open_cmd)
      term_win = vim.api.nvim_get_current_win()
    else
      term_win = open_beside(asked, split, height, tab)
    end
  end)
  if not ok then
    notify.warn("Could not open terminal split: " .. tostring(err))
    return
  end

  local term_buf = vim.api.nvim_win_get_buf(term_win)
  local job_opts = {
    cwd = dir,
    on_exit = function(_, code)
      if close_on_ok and code == 0 then
        pcall(vim.api.nvim_buf_delete, term_buf, { force = true })
      end
    end,
  }
  -- `termopen()` is deprecated since 0.11, where jobstart's `term = true` does
  -- the same thing. 0.11 is the plugin's minimum; the old call stays for
  -- anything older -- suppressed there because the deprecation is the point.
  local job
  local function start()
    if vim.fn.has("nvim-0.11") == 1 then
      job = vim.fn.jobstart(cmd, vim.tbl_extend("force", job_opts, { term = true }))
    else
      ---@diagnostic disable-next-line: deprecated
      job = vim.fn.termopen(cmd, job_opts)
    end
  end
  -- the job takes the current buffer
  if here then
    start()
  else
    vim.api.nvim_win_call(term_win, start)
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
  local asked = {
    tab = vim.api.nvim_get_current_tabpage(),
    win = vim.api.nvim_get_current_win(),
    buf = vim.api.nvim_get_current_buf(),
  }
  local prompt = "$ (" .. vim.fn.fnamemodify(dir, ":~") .. ") "
  require("ui.kit").input({
    title = prompt,
    on_submit = function(cmd)
      if not cmd or cmd == "" then return end
      run_in_terminal(dir, cmd, _opts.close_on_ok, _opts.split, _opts.height, asked)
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
