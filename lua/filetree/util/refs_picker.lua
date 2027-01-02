---@module 'filetree.util.refs_picker'
--- Multi-select picker over a list of `{file, line}` references, with
--- a file preview and Tab/C-a multi-select. Telescope by default, fzf-lua if
--- preferred, a quickfix-list fallback when neither is installed.
---
--- Built for the trash feature's "inspect references" flow (see
--- features/fileops/trash), but adapter-agnostic and reusable anywhere a
--- caller has a list of `{file, line, display}` entries and wants the user
--- to pick a subset of them.
---
---   local refs_picker = require("filetree.util.refs_picker")
---   refs_picker.pick(refs, { prefer = "auto", title = "References" },
---     function(selected) ... end,  -- on_confirm, NOT called on cancel
---     function() ... end)          -- on_cancel
---
--- Telescope/fzf-lua: Enter confirms — the multi-selection if the user
--- toggled any entries (Tab, or C-a for all), else just the entry under the
--- cursor. Esc/q calls `on_cancel`.
---
--- Quickfix fallback: populates the quickfix list and opens it; the user
--- prunes unwanted entries themselves (normal buffer editing, e.g. `dd`) and
--- confirms via `M.qf_confirm()` / backs out via `M.qf_cancel()`, exposed as
--- commands (wired to `:Filetree mdrefs confirm|cancel` by the caller).
--- Closing the quickfix window backs out as well, and so does another pick
--- started meanwhile. Each calls `on_cancel`.

local au = require("filetree.util.autocmd")
local path = require("filetree.util.path")
local notify = require("filetree.util.notify").create("[filetree]")
local list = require("lib.nvim.ui.list")

local M = {}

-- ── Telescope ─────────────────────────────────────────────────────────────────

---`order` with the engine set in pickers.nvim in front, when this plugin has a list for it
---(`lib.nvim.pick.auto`; a lib.nvim without it keeps the order of this plugin).
---@param order string[]
---@return string[]
local function auto_order(order)
  local has_pick, pick = pcall(require, "lib.nvim.pick")
  if has_pick and type(pick.auto) == "function" then return pick.auto(order, { listed = true }) end
  return order
end

---@internal
---Show `refs` via telescope.nvim; returns false when telescope isn't installed.
---@param refs table[]
---@param title string
---@param on_confirm fun(selected: table[])
---@param on_cancel fun()
---@return boolean
local function via_telescope(refs, title, on_confirm, on_cancel)
  local ok = pcall(require, "telescope")
  if not ok then return false end
  local pickers = require("telescope.pickers")
  local finders = require("telescope.finders")
  local conf = require("telescope.config").values
  local actions = require("telescope.actions")
  local action_state = require("telescope.actions.state")

  pickers
    .new({}, {
      prompt_title = title,
      finder = finders.new_table({
        results = refs,
        entry_maker = function(r)
          return {
            value = r,
            display = r.label or string.format(
              "%s:%d  %s",
              path.relative(r.file, vim.fn.getcwd()),
              r.line,
              r.display
            ),
            ordinal = r.file .. " " .. (r.label or r.display),
            filename = r.file,
            lnum = r.line,
          }
        end,
      }),
      sorter = conf.generic_sorter({}),
      previewer = conf.grep_previewer({}),
      attach_mappings = function(prompt_bufnr, map)
        local function confirm()
          local picker = action_state.get_current_picker(prompt_bufnr)
          local multi = picker:get_multi_selection()
          local chosen = {}
          if #multi > 0 then
            for _, e in ipairs(multi) do
              chosen[#chosen + 1] = e.value
            end
          else
            -- Not action_state.get_selected_entry(): one global for all pickers, it still names the entry of the
            -- last one until this list is there.
            local cur = picker:get_selection()
            -- `refs` is never empty: nothing selected with nothing typed means the list is still to come. Confirming
            -- "none of them" is for a filter that matches nothing.
            if not cur and picker:_get_prompt() == "" then return end
            if cur then chosen[1] = cur.value end
          end
          actions.close(prompt_bufnr)
          on_confirm(chosen)
        end
        local function cancel()
          actions.close(prompt_bufnr)
          on_cancel()
        end
        actions.select_default:replace(confirm)
        -- Dedicated picker-local keymaps for <Esc>/q, NOT actions.close:replace():
        -- `close` is a shared action object other telescope machinery (including
        -- our own `confirm` above) calls to actually close the window -- replacing
        -- it globally would make every future call to actions.close() re-invoke
        -- `cancel`, which itself calls actions.close(), i.e. infinite recursion
        -- (and it would leak into every other telescope picker in the session).
        map({ "i", "n" }, "<esc>", cancel)
        map("n", "q", cancel)
        map({ "i", "n" }, "<C-a>", actions.select_all)
        return true
      end,
    })
    :find()
  return true
end

-- ── fzf-lua ───────────────────────────────────────────────────────────────────

---@internal
---Show `refs` via fzf-lua; returns false when fzf-lua isn't installed.
---@param refs table[]
---@param title string
---@param on_confirm fun(selected: table[])
---@param on_cancel fun()
---@return boolean
local function via_fzflua(refs, title, on_confirm, on_cancel)
  local ok, fzf = pcall(require, "fzf-lua")
  if not ok then return false end

  -- fzf-lua's builtin previewer auto-detects the ripgrep/vimgrep
  -- "file:line:col:text" line shape, so entries are plain strings.
  local lines, by_line = {}, {}
  for _, r in ipairs(refs) do
    local line = string.format("%s:%d:1:%s", r.file, r.line, r.display)
    lines[#lines + 1] = line
    by_line[line] = r
  end

  fzf.fzf_exec(lines, {
    prompt = title .. "> ",
    fzf_opts = { ["--multi"] = true },
    keymap = { fzf = { ["ctrl-a"] = "select-all" } },
    actions = {
      -- A non-"default" action key makes fzf-lua add it to fzf's `--expect`
      -- list (see actions.lua's `M.expect`), so Esc is reported as a real
      -- keypress instead of silently exiting with no callback at all.
      ["esc"] = function(_selected, _o)
        on_cancel()
      end,
      ["default"] = function(selected)
        local chosen = {}
        for _, s in ipairs(selected or {}) do
          local r = by_line[s]
          if r then chosen[#chosen + 1] = r end
        end
        on_confirm(chosen)
      end,
    },
  })
  return true
end

-- ── Quickfix fallback ─────────────────────────────────────────────────────────

---@class FiletreeRefsPickerPending
---@field refs table[]
---@field on_confirm fun(selected: table[])
---@field on_cancel fun()
---@field back? integer  the window the list was opened from

---@type FiletreeRefsPickerPending|nil
local _qf_pending = nil

local QF_GROUP = "filetree_refs_picker_qf"

---@internal
---Take the pending pick, so that it is answered once and its window may close.
---@return FiletreeRefsPickerPending|nil
local function qf_take()
  local pending = _qf_pending
  _qf_pending = nil
  au.group(QF_GROUP, true)
  return pending
end

---@internal
---Go back to the window the list was opened from. Neovim 0.12 does that itself, 0.11 picks a window by the layout.
---Only for a list that had the focus when it was closed.
---@param pending FiletreeRefsPickerPending
local function qf_back(pending)
  local win = pending.back
  if
    win
    and vim.api.nvim_win_is_valid(win)
    and vim.api.nvim_win_get_tabpage(win) == vim.api.nvim_get_current_tabpage()
  then
    vim.api.nvim_set_current_win(win)
  end
end

---@internal
---@param pending FiletreeRefsPickerPending
local function qf_close(pending)
  local had_focus = vim.fn.getqflist({ winid = 0 }).winid == vim.api.nvim_get_current_win()
  if pcall(vim.cmd.cclose) and had_focus then qf_back(pending) end
end

---@internal
---Populate and open the quickfix list as the always-available picker fallback.
---@param refs table[]
---@param title string
---@param on_confirm fun(selected: table[])
---@param on_cancel fun()
---@param hint? string  Explanation of the confirm step; default talks about reference cleanup.
local function via_quickfix(refs, title, on_confirm, on_cancel, hint)
  local items = {}
  for _, r in ipairs(refs) do
    items[#items + 1] = {
      filename = r.file,
      lnum = r.line,
      text = r.label or r.display,
      user_data = { filetree_ref = r.file },
    }
  end
  -- a list that is open already was opened from somewhere else
  local from = vim.fn.getqflist({ winid = 0 }).winid == 0 and vim.api.nvim_get_current_win() or nil
  list.qf(items, title, { action = "r" })
  ---@type FiletreeRefsPickerPending
  local pending = { refs = refs, on_confirm = on_confirm, on_cancel = on_cancel, back = from }
  _qf_pending = pending
  local group = au.group(QF_GROUP, true)
  local win = vim.fn.getqflist({ winid = 0 }).winid
  if win ~= 0 then
    au.acmd("WinClosed", {
      group = group,
      pattern = tostring(win),
      desc = "[filetree] Closing the list of references backs out of the pick",
      callback = function()
        local landed
        if vim.api.nvim_get_current_win() == win then
          au.acmd("WinEnter", {
            group = group,
            once = true,
            desc = "[filetree] Where closing the list of references leads",
            callback = function()
              landed = vim.api.nvim_get_current_win()
            end,
          })
        end
        -- later: what comes next opens a window, and this one is still closing
        vim.schedule(function()
          if _qf_pending ~= pending then return end
          qf_take()
          -- not when something has gone to another window since
          if landed == vim.api.nvim_get_current_win() then qf_back(pending) end
          on_cancel()
        end)
      end,
    })
  end
  local explanation = hint
    or (
      "References in the quickfix list. Delete lines (e.g. `dd`) for "
      .. "references you do NOT want cleaned up, then run `:Filetree mdrefs confirm`."
    )
  notify.info(explanation .. "\nTo back out instead: close the list or `:Filetree mdrefs cancel`.")
end

---Confirm the quickfix-fallback flow: whatever remains in the quickfix list
---(after the user pruned unwanted lines) is treated as the selection.
---No-op when there's no pending quickfix picker.
function M.qf_confirm()
  local pending = qf_take()
  if not pending then return end

  local remaining, kept = vim.fn.getqflist(), {}
  -- file → line → the first reference there. Built once: comparing every row of the list with every reference
  -- takes seconds for a few thousand of them.
  local by_place = {}
  for _, r in ipairs(pending.refs) do
    local file = path.slashify(r.file)
    local lines = by_place[file]
    if not lines then
      lines = {}
      by_place[file] = lines
    end
    lines[r.line] = lines[r.line] or r
  end
  for _, item in ipairs(remaining) do
    local ok, name = pcall(vim.api.nvim_buf_get_name, item.bufnr)
    if ok then
      -- a link and what it leads to share one buffer, which has the name of only one of them
      local own = type(item.user_data) == "table" and item.user_data.filetree_ref
      local lines = by_place[path.slashify(own or name)]
      local r = lines and lines[item.lnum]
      if r then kept[#kept + 1] = r end
    end
  end

  qf_close(pending)
  pending.on_confirm(kept)
end

---Back out of the quickfix-fallback flow without confirming anything.
function M.qf_cancel()
  local pending = qf_take()
  if not pending then return end
  qf_close(pending)
  pending.on_cancel()
end

-- ── Public API ────────────────────────────────────────────────────────────────

---@class FiletreeRefsPickerOpts
---@field prefer? "auto"|"telescope"|"fzf-lua"|"quickfix"
---@field title?  string
---@field qf_hint? string  Replaces the quickfix fallback's explanation of its confirm step.

-- An entry may carry `label`: shown instead of the "file:line  display" row
-- (telescope, quickfix) -- for entries that are files, not sites in a file.

---Show `refs` in a picker and let the user choose a subset.
---@param refs table[]  {file, line, target, display}[]
---@param opts FiletreeRefsPickerOpts|nil
---@param on_confirm fun(selected: table[])  Called with the chosen subset (never on cancel).
---@param on_cancel fun()  Called when the user backs out without confirming.
function M.pick(refs, opts, on_confirm, on_cancel)
  opts = opts or {}
  -- a pick still open in the quickfix list ends here: its caller is told before this one can be confirmed
  local replaced = qf_take()
  if replaced then replaced.on_cancel() end
  local title = opts.title or "References"
  local prefer = opts.prefer or "auto"

  if prefer == "telescope" then
    if not via_telescope(refs, title, on_confirm, on_cancel) then
      notify.warn("telescope.nvim not available")
    end
    return
  end
  if prefer == "fzf-lua" then
    if not via_fzflua(refs, title, on_confirm, on_cancel) then
      notify.warn("fzf-lua not available")
    end
    return
  end
  if prefer == "quickfix" then
    via_quickfix(refs, title, on_confirm, on_cancel, opts.qf_hint)
    return
  end

  -- auto: the engine set in pickers.nvim, else telescope -> fzf-lua -> quickfix (always
  -- available, no plugin needed)
  for _, engine in ipairs(auto_order({ "telescope", "fzf-lua" })) do
    local via = engine == "telescope" and via_telescope or via_fzflua
    if via(refs, title, on_confirm, on_cancel) then return end
  end
  via_quickfix(refs, title, on_confirm, on_cancel, opts.qf_hint)
end

---@param refs table[]
---@param title string
---@return boolean shown
local function browse_telescope(refs, title)
  if not pcall(require, "telescope") then return false end
  local pickers = require("telescope.pickers")
  local finders = require("telescope.finders")
  local conf = require("telescope.config").values
  pickers
    .new({}, {
      prompt_title = title,
      finder = finders.new_table({
        results = refs,
        entry_maker = function(r)
          return {
            value = r,
            display = string.format(
              "%s:%d  %s",
              path.relative(r.file, vim.fn.getcwd()),
              r.line,
              r.display
            ),
            ordinal = r.file .. " " .. r.display,
            filename = r.file,
            lnum = r.line,
            col = r.col,
          }
        end,
      }),
      sorter = conf.generic_sorter({}),
      previewer = conf.grep_previewer({}),
      get_selection_window = require("filetree.util.window").telescope_target,
    })
    :find()
  return true
end

---@param refs table[]
---@param title string
---@return boolean shown
local function browse_fzflua(refs, title)
  if not pcall(require, "fzf-lua") then return false end
  local lines = {}
  for _, r in ipairs(refs) do
    lines[#lines + 1] = string.format("%s:%d:%d:%s", r.file, r.line, r.col or 1, r.display)
  end
  require("fzf-lua").fzf_exec(lines, {
    prompt = title .. "> ",
    previewer = "builtin",
    actions = require("fzf-lua").defaults.actions.files,
  })
  return true
end

-- ── Browse (jump, no selection) ───────────────────────────────────────────────

---Show `refs` in a picker whose Enter simply jumps to the entry -- the
---read-only counterpart of `M.pick` (no confirm/cancel flow, no pruning).
---Telescope and fzf-lua use their own file-jump default; without either the
---entries land in the quickfix list, where `<CR>` jumps natively.
---@param refs table[]  {file, line, display}[]
---@param opts FiletreeRefsPickerOpts|nil
function M.browse(refs, opts)
  opts = opts or {}
  local title = opts.title or "References"
  local prefer = opts.prefer or "auto"

  local engines = prefer == "auto" and auto_order({ "telescope", "fzf-lua" }) or { prefer }
  for _, engine in ipairs(engines) do
    if engine == "telescope" and browse_telescope(refs, title) then return end
    if engine == "fzf-lua" and browse_fzflua(refs, title) then return end
  end

  local items = {}
  for _, r in ipairs(refs) do
    items[#items + 1] = { filename = r.file, lnum = r.line, col = r.col, text = r.display }
  end
  list.qf(items, title, { action = "r" })
end

return M
