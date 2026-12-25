---@module 'filetree.features.nav.auto_reveal'
--- Automatically reveal the current editor buffer in the tree.
---
--- Unlike cwd_sync (which changes the working directory), auto_reveal never
--- changes the cwd. On every buffer switch it:
---   1. Scrolls to the file's line if it is already rendered (cheap).
---   2. Otherwise expands collapsed parent directories to reveal it, within
---      the tree's CURRENT root (adapter.open_reveal is called with that
---      root pinned) -- so the tree's root stays where it was. Unless a root
---      provider (`filetree.roots`) gives a narrower root inside it (a case
---      folder inside the repository the tree shows): then the tree re-roots
---      there, as the tree toggle does.
---   3. When the file lives OUTSIDE the current root, it belongs to another
---      project than the one the tree shows: the tree stays as it is. With
---      `follow_root = true` it re-roots to wherever
---      filetree.util.target_dir resolves for that file (the same resolver
---      cwd_sync uses, so both agree on the target), except when cwd_sync is
---      already doing its own reveal for this switch
---      (cwd_sync.reveal_active()). No cwd change happens here either way;
---      getting Neovim's own cwd there too is still cwd_sync's job (or the
---      tree plugin's native cwd-follow, e.g. neo-tree's bind_to_cwd +
---      follow_current_file).
---
---      `:Filetree reveal` is asked for by hand, so it re-roots for a file
---      outside as well, unless `follow_root = false`.
---
--- Debounced to avoid spam during rapid buffer switching. Automatically
--- pauses when the cursor is inside the tree window to prevent feedback
--- loops. Can also be paused programmatically (e.g. during batch ops).
---
--- Entering the tree window (`<C-w>w`, `<C-h>`, `:wincmd h`, a mouse click)
--- syncs the tree cursor to the file you came from, before the pause is armed.
--- Without that, landing on the right node depended on whether the debounced
--- BufEnter reveal happened to have fired first: switch buffers and step into
--- the tree inside the debounce window and the reveal arrives to find the
--- cursor already in the tree, drops itself, and leaves you on whatever node
--- you last touched. Same for stepping out and back in inside the pause. The
--- reveal-on-enter does not go through the debounce and does not consult the
--- entry pause -- it *is* the entry -- so where the cursor lands no longer
--- depends on how fast the window switch was.
---
--- Config:
---   enabled        boolean
---   debounce_ms    integer   Delay after BufEnter (default 150ms).
---   ignore_ft      string[]  Filetypes to never trigger reveal (e.g. lazy, mason).
---   only_if_open   boolean   Only reveal when tree window is visible (default true).
---   sync_on_enter  boolean   Move the tree cursor onto the current file's node
---                            when the tree window is entered (default true).
---   follow_root    boolean?  Unset (default): a file outside the tree's root
---                            leaves the tree alone; a root provider's narrower
---                            root inside it is followed. true: re-root for a
---                            file outside too. false: never re-root.
---
--- User commands:
---   :FiletreeAutoRevealPause [ms]   Pause for N ms (default 2000).
---   :FiletreeAutoRevealResume       Resume immediately.
---   :FiletreeRevealCurrent          Force reveal now.

local bufevents = require("filetree.util.bufevents")
local au = require("filetree.util.autocmd")
local bufutil = require("filetree.util.buffer")
local dir_reader = require("filetree.util.dir_reader")
local lib_debounce = require("lib.nvim.debounce")
local path_util = require("filetree.util.path")
local target_dir_util = require("filetree.util.target_dir")
local place_cursor = require("filetree.util.place_cursor")
local M = {}

---@type FiletreeAutoRevealConfig
local DEFAULTS = {
  enabled = false,
  debounce_ms = 150,
  ignore_ft = {
    "neo-tree",
    "NvimTree",
    "filetree",
    "netrw",
    "TelescopePrompt",
    "fzf",
    "lazy",
    "mason",
    "trouble",
    "qf",
    "help",
    "man",
    "terminal",
    "nofile",
    "prompt",
  },
  only_if_open = true,
  sync_on_enter = true,
  -- follow_root: unset on purpose, see the module header
}

---@type FiletreeAutoRevealConfig
local _cfg = vim.deepcopy(DEFAULTS)

---Option schema (see `filetree.config.schema`): exactly what
---`features.auto_reveal` accepts. Keep it in step with the keys this module reads;
---`TESTS/config_schema.lua` fails when it drifts.
---@type FiletreeSchema
M.SCHEMA = {
  debounce_ms = { "number", min = 0 },
  ignore_ft = { "table", of = "string" },
  only_if_open = "boolean",
  sync_on_enter = "boolean",
  follow_root = "boolean",
}

---@type FiletreeAdapter?
local _adapter = nil

---Built in M.setup() via `filetree.util.target_dir` (default markers/policy,
---the same as cwd_sync's own default -- this is a fallback, not meant to be
---separately tuned; use cwd_sync itself for that) -- used by `reveal_to`
---when `follow_root` needs to re-root for a file outside the tree's current
---root.
---@type fun(file: string): string
local _resolve_target_dir

---Explicit pauses only -- `M.pause()`, `:Filetree reveal pause`. Kept separate
---from the entry pause below so that a caller pausing reveals for a batch
---operation still silences everything, while merely stepping into the tree does
---not disable the reveal-on-enter that stepping into the tree is supposed to do.
---@type integer  monotonic timestamp (vim.uv.hrtime) after which reveals are active
local _paused_until = 0

---Set when the tree window is entered: suppresses the *editor-driven* reveal for
---a moment, so leaving the tree does not immediately drag the tree cursor off
---the node the user just navigated to. Deliberately not consulted by the
---reveal-on-enter -- re-entering the tree within the window would otherwise skip
---the sync and land on a stale node, which is the very unreliability this
---feature exists to remove.
---@type integer  monotonic timestamp (vim.uv.hrtime) after which reveals are active
local _tree_pause_until = 0

---Last real file seen in an editor window of each tab, as the fallback for
---`current_file_path()` when the window we came from holds something else
---(a terminal, help, a picker) or is already gone. Per tab: every tab has its
---own tree, and the file entered last in another tab belongs to another
---project (revealing it re-rooted the tree of this tab to that project).
---@type table<integer, string>
local _last_editor_path = {}

---Whether the window that was left last is a floating one. Focus that comes back to the tree from a
---float (a menu, a dialog, a prompt, a viewer) is not the user stepping into the tree: the float was
---opened from the node the cursor is on, and what it does applies to that node.
---@type boolean
local _left_float = false

---@type integer?
local _augroup = nil

---Debounce handle built in M.setup() (needs `_cfg.debounce_ms`); `{ call, cancel }`.
---@type table?
local _debounce = nil

-- ── Helpers ───────────────────────────────────────────────────────────────────

---@internal
---@return boolean
local function is_paused()
  return (vim.uv or vim.loop).hrtime() < _paused_until
end

---@internal
---@return boolean
local function tree_paused()
  return (vim.uv or vim.loop).hrtime() < _tree_pause_until
end

---@internal
---@return boolean
local function tree_is_open()
  if not _adapter then return false end
  local winid = _adapter.get_winid and _adapter.get_winid() or -1
  return winid > 0 and vim.api.nvim_win_is_valid(winid)
end

---@internal
---@return boolean
local function cursor_in_tree()
  if not _adapter then return false end
  local winid = _adapter.get_winid and _adapter.get_winid() or -1
  return winid > 0 and vim.api.nvim_get_current_win() == winid
end

---@internal
---@param bufnr integer
---@return boolean
local function should_ignore(bufnr)
  local ft = vim.bo[bufnr].filetype
  local bt = vim.bo[bufnr].buftype
  if bt ~= "" and bt ~= "acwrite" then return true end
  for _, ignored in ipairs(_cfg.ignore_ft) do
    if ft == ignored then return true end
  end
  return false
end

-- ── Reveal logic ──────────────────────────────────────────────────────────────

---Ask the cwd_mode feature what its active policy wants for this file.
---Mirrors cwd_sync's own `policy()` -- returns nil (no opinion, resolve
---normally) when the feature is absent, disabled, or in "follow" mode.
---@internal
---@param path string
---@return FiletreeCwdDecision?
---@see filetree.features.nav.cwd_mode
local function policy_decision(path)
  local mode = require("filetree.features").require("cwd_mode")
  if not mode or type(mode.decide) ~= "function" then return nil end
  local ok, decision = pcall(mode.decide, path)
  return ok and decision or nil
end

---`_adapter.open_reveal(path, 0, root)`, then the cursor onto the node.
---
---`open_reveal` only guarantees the node becomes *rendered*. Neo-tree reveals
---through a debounced, asynchronous rescan, and when that is driven from inside
---the tree window it leaves the cursor where it was instead of jumping to the
---revealed node -- so the tree expands correctly and the cursor sits on the root
---line. `util.place_cursor` puts the cursor there once the node turns up, and
---gives up as soon as the tree cursor leaves the line it was on when the reveal
---was issued (the tree plugin focused the node itself, or the user moved on).
---@internal
---@param path string
---@param root string
local function do_open_reveal(path, root)
  local winid = _adapter.get_winid and _adapter.get_winid() or -1
  local anchor = nil
  if winid > 0 and vim.api.nvim_win_is_valid(winid) then
    local ok, pos = pcall(vim.api.nvim_win_get_cursor, winid)
    if ok then anchor = pos[1] end
  end
  pcall(_adapter.open_reveal, path, 0, root)
  if anchor then
    place_cursor.when_rendered(function()
      return _adapter
    end, path, { anchor = anchor })
  end
end

---The root a provider of `filetree.roots` gives for `path` when it lies strictly inside the tree's current `root`
---(a case folder inside the repository the tree shows), or nil. nil too when the tree already sits at that root or
---below it (the person went into a sub folder: that stays), with `follow_root = false`, while cwd_sync does its own
---reveal, and while a cwd_mode policy decides the root (`lock`, `manual`, ...: a pin wins).
---@internal
---@param path string
---@param root string  the tree's current root
---@return string?
local function provided_root(path, root)
  if _cfg.follow_root == false then return nil end
  local roots = require("filetree.roots")
  if not roots.any() then return nil end
  local dir = roots.resolve(path)
  if type(dir) ~= "string" or dir == "" then return nil end
  if
    path_util.is_under(root, dir)
    or not path_util.is_under(dir, root)
    or not path_util.is_under(path, dir)
  then
    return nil
  end
  local cwd_sync = require("filetree.features").require("cwd_sync")
  if cwd_sync and cwd_sync.reveal_active() then return nil end
  if policy_decision(path) then return nil end
  return dir
end

---Move the tree cursor onto `path`, expanding parents if it takes that. No
---guards: every caller has already decided that a reveal is wanted.
---@internal
---@param path string
---@param by_hand boolean?  asked for by the person, not by a buffer switch: a file outside the root counts too
local function reveal_to(path, by_hand)
  if not _adapter then return end
  -- The name of a buffer has its folder resolved, the nodes carry the spelling of the tree's root.
  local shown = type(_adapter.get_root_path) == "function" and _adapter.get_root_path() or ""
  local node_path = shown ~= "" and path_util.in_root(path, shown) or path

  -- A root provider's narrower root first: a case folder inside the repository the tree shows is the root
  -- `tree_toggle`, `cwd_mode` and `target_dir` give that file, so following the buffer lands there too -- not
  -- inside the repository, with the root left where it was (and, for a folder created a moment ago, the cursor
  -- left wherever the expansion stopped).
  if type(_adapter.get_root_path) == "function" and type(_adapter.open_reveal) == "function" then
    local current = _adapter.get_root_path()
    local narrower = current and current ~= "" and provided_root(path, current)
    if narrower then
      do_open_reveal(path_util.in_root(path, narrower), narrower)
      return
    end
  end

  -- Fast path: the file is already rendered (its parent dirs are expanded) —
  -- just move the tree cursor to it (cheap; the adapter caches the path→line map).
  if type(_adapter.get_node_line) == "function" and type(_adapter.scroll_to_line) == "function" then
    local line = _adapter.get_node_line(node_path)
    if line then
      _adapter.scroll_to_line(line)
      return
    end
  end

  if type(_adapter.get_root_path) ~= "function" or type(_adapter.open_reveal) ~= "function" then
    return
  end
  local root = _adapter.get_root_path()
  if not (root and root ~= "") then return end

  -- Within the tree's CURRENT root: the node is not currently visible (a
  -- parent dir is collapsed) — expand to reveal it, root unchanged.
  if path_util.is_under(path, root) then
    do_open_reveal(node_path, root)
    return
  end

  -- Outside the current root the file is of another project: opening it must not
  -- throw the tree over. Only with `follow_root`, or when asked for by hand:
  -- re-root to wherever the file belongs, unless cwd_sync is already handling this switch
  -- with its own reveal (both resolve the identical directory via
  -- filetree.util.target_dir, so this is only ever redundant work to skip,
  -- never a conflict to avoid).
  if _cfg.follow_root == false or not (_cfg.follow_root or by_hand) then return end
  local cwd_sync = require("filetree.features").require("cwd_sync")
  -- (it leaves the tree alone for a file outside when `follow_root` is unset: asked for by hand, it is up to us)
  local ours = by_hand and _cfg.follow_root == nil
  if cwd_sync and cwd_sync.reveal_active() and not ours then return end

  local decision = policy_decision(path)
  if decision and decision.reveal == false then return end

  local new_root = (decision and decision.root)
    or (_resolve_target_dir and _resolve_target_dir(path))
  if new_root and new_root ~= "" then
    do_open_reveal(path_util.in_root(path, new_root), new_root)
  end
end

---Whether the tree may follow the editor now.
---@internal
---@param tab integer?  the tab the file was entered in; the tree of another tab has another project
---@param by_hand boolean?  see `reveal_to`
---@return boolean
local function may_reveal(tab, by_hand)
  if not _adapter then return false end
  if tab and tab ~= vim.api.nvim_get_current_tabpage() then return false end
  -- the pauses are there to keep the tree from moving by itself; asked for by hand, it moves
  if not by_hand and (is_paused() or tree_paused()) then return false end
  if cursor_in_tree() then return false end
  return not _cfg.only_if_open or tree_is_open()
end

---Counts the files entered: an answer for an earlier one is dropped.
local _entered = 0

---@return string  "": there is none.
local function tree_root()
  return _adapter and _adapter.get_root_path and _adapter.get_root_path() or ""
end

---The editor-driven reveal: something entered a buffer, follow it in the tree. The folders are asked first, in a
---thread: the tree stays as it is until that of the file and its own root answer.
---@internal
---@param path string
---@param tab integer?
local function do_reveal(path, tab)
  if not may_reveal(tab) then return end
  local mine = _entered
  dir_reader.ask({ path, tree_root() }, function()
    if mine == _entered and may_reveal(tab) then reveal_to(path) end
  end)
end

---The files the user may have been looking at before stepping into the tree, best first. Prefers the
---window actually left behind (`winnr("#")`) over the alternate buffer or the
---last BufEnter, because with several editor windows open those disagree — and
---the one the user came from is the one they mean.
---@internal
---@return string[]
local function files_left()
  local out = {}
  local nr = vim.fn.winnr("#")
  if nr > 0 then
    local win = vim.fn.win_getid(nr)
    -- win_getid(0) is the *current* window, so a stale `#` must not fall through
    -- to it: that would resolve to the tree buffer and be discarded a line later
    -- anyway, but only by accident.
    if win ~= 0 and win ~= vim.api.nvim_get_current_win() and vim.api.nvim_win_is_valid(win) then
      local buf = vim.api.nvim_win_get_buf(win)
      if not should_ignore(buf) then
        local p = vim.api.nvim_buf_get_name(buf)
        if p ~= "" then out[1] = p end
      end
    end
  end
  local last = _last_editor_path[vim.api.nvim_get_current_tabpage()]
  if last and last ~= out[1] then out[#out + 1] = last end
  return out
end

---Whether the `WinEnter` being handled is the user stepping into the tree window from a window
---beside it. Two things look the same to an autocmd on the tree buffer and are not that:
---
--- - A window that was just created shows the buffer of the window it was created from until its
---   own buffer is set, and `WinEnter` fires in between. A float opened from the tree (every menu,
---   dialog and prompt) therefore "enters the tree buffer" in a window that is not the tree.
--- - Focus coming back to the tree when such a float closes.
---
---In both the cursor is on the node the float belongs to; moving it to the editor's file made a
---right click act on another node than the one clicked, and every dialog opened from the tree
---leave the cursor somewhere else.
---@internal
---@return boolean
local function stepped_into_tree()
  local win = vim.api.nvim_get_current_win()
  local tree_win = _adapter and _adapter.get_winid and _adapter.get_winid() or nil
  if tree_win and tree_win > 0 and vim.api.nvim_win_is_valid(tree_win) then
    -- the adapter knows its window (a floating tree is one too): any other only shows the buffer
    if tree_win ~= win then return false end
  elseif vim.api.nvim_win_get_config(win).relative ~= "" then
    -- it cannot say (the tree is being opened right now): a float is taken for a window passing by
    return false
  end
  return not _left_float
end

---The line `path` has in the tree, if that takes no look at the disk: the file was found readable when it was
---entered, it lies below the root as the tree spells it, and nobody else has a say in the root.
---@internal
---@param path string
---@return integer?
local function line_known(path)
  if path ~= _last_editor_path[vim.api.nvim_get_current_tabpage()] then return nil end
  if type(_adapter.get_node_line) ~= "function" or type(_adapter.scroll_to_line) ~= "function" then
    return nil
  end
  if require("filetree.roots").any() then return nil end
  local root = tree_root()
  if root == "" or #path_util.in_root_asks(path, root) > 0 then return nil end
  return _adapter.get_node_line(path)
end

---Put the tree cursor on the current file's node, on entering the tree window.
---Unlike `do_reveal` this runs *while* the cursor is in the tree — that is the
---point — and ignores the entry pause it is about to arm. An explicit
---`M.pause()` still silences it: a batch operation that asked for no reveals
---means no reveals.
---
---A node that is on screen is gone to at once. Otherwise the folders are asked first, in a thread, and the cursor
---moves when they answer, unless it was moved or the tree was left by then.
---@internal
local function sync_on_enter()
  if not _cfg.sync_on_enter then return end
  if not _adapter or is_paused() then return end
  if not stepped_into_tree() then return end
  local paths = files_left()
  if not paths[1] then return end

  local line = line_known(paths[1])
  if line then
    -- A reveal queued by the BufEnter that brought us here is now redundant, and
    -- would fire from inside the tree only to drop itself.
    if _debounce then _debounce.cancel() end
    _adapter.scroll_to_line(line)
    return
  end

  local win = vim.api.nvim_get_current_win()
  local at = vim.api.nvim_win_get_cursor(win)[1]
  paths[#paths + 1] = tree_root()
  dir_reader.ask(paths, function()
    if not _adapter or is_paused() or vim.api.nvim_get_current_win() ~= win then return end
    if vim.api.nvim_win_get_cursor(win)[1] ~= at then return end
    paths[#paths] = nil
    for _, path in ipairs(paths) do
      if vim.fn.filereadable(path) == 1 then
        if _debounce then _debounce.cancel() end
        return reveal_to(path)
      end
    end
  end)
end

-- ── Public API ────────────────────────────────────────────────────────────────

---Pause auto-reveal for `ms` milliseconds.
---@param ms? integer  Default 2000ms.
function M.pause(ms)
  ms = ms or 2000
  _paused_until = (vim.uv or vim.loop).hrtime() + (ms * 1e6)
end

---Resume auto-reveal immediately.
function M.resume()
  _paused_until = 0
end

---Reveal the current buffer right now (`:Filetree reveal`), a file outside the tree's root too.
---Works during a pause as well, and leaves the pause as it is.
function M.reveal_current()
  local bufnr = vim.api.nvim_get_current_buf()
  local path = vim.api.nvim_buf_get_name(bufnr)
  if path and path ~= "" and vim.fn.filereadable(path) == 1 and may_reveal(nil, true) then
    reveal_to(path, true)
  end
end

---@return boolean
function M.is_paused()
  return is_paused()
end

-- ── Setup ─────────────────────────────────────────────────────────────────────

---@param config FiletreeAutoRevealConfig
---@param adapter FiletreeAdapter
function M.setup(config, adapter)
  if not config.enabled then return end
  _cfg = vim.tbl_deep_extend("force", vim.deepcopy(DEFAULTS), config)
  _adapter = adapter
  -- Built from cwd_sync's OWN configured root_markers/use_project_root
  -- (falling back to target_dir's defaults when cwd_sync's section is absent,
  -- e.g. the user never touched it) rather than target_dir_util's bare
  -- defaults -- both features must resolve the identical directory for the
  -- same file, per this module's own header comment, and cwd_sync is the one
  -- of the two with a schema exposing those knobs to the user
  -- (features.cwd_sync.root_markers / .use_project_root); reading its config
  -- here instead of hardcoding target_dir's defaults is what actually keeps
  -- that promise when the user customizes them.
  local cwd_sync_cfg = require("filetree.config").get().features.cwd_sync or {}
  _resolve_target_dir = target_dir_util.new({
    root_markers = cwd_sync_cfg.root_markers,
    use_project_root = cwd_sync_cfg.use_project_root,
  })

  if _debounce then _debounce.cancel() end
  _debounce = lib_debounce.new(do_reveal, _cfg.debounce_ms)

  bufevents.register("auto_reveal", "BufEnter:editor", {
    desc = "[filetree] Reveal the entered file in the tree",
    priority = bufevents.PRIORITY.REVEAL,
    load = function(ctx)
      if should_ignore(ctx.buf) then return end
      local path = vim.api.nvim_buf_get_name(ctx.buf)
      if not path or path == "" then return end
      _entered = _entered + 1
      local mine = _entered
      local win, here = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_tabpage()
      dir_reader.ask({ path }, function()
        if mine ~= _entered or not bufutil.shows(win, ctx.buf) then return end
        if vim.fn.filereadable(path) == 0 then return end
        -- forget the tabs that are gone, so the table does not grow with every tab ever opened
        for tab in pairs(_last_editor_path) do
          if not vim.api.nvim_tabpage_is_valid(tab) then _last_editor_path[tab] = nil end
        end
        _last_editor_path[here] = path
        if _debounce then _debounce.call(path, here) end
      end)
    end,
  })

  -- Entering the tree: land on the current file's node, then hold reveals off
  -- for a moment so leaving again doesn't immediately drag the cursor away.
  bufevents.register("auto_reveal", "WinEnter:tree", {
    desc = "[filetree] Reveal the current file when the tree window is entered",
    priority = bufevents.PRIORITY.REVEAL,
    load = function()
      sync_on_enter()
      _tree_pause_until = (vim.uv or vim.loop).hrtime() + (500 * 1e6)
    end,
  })

  -- which kind of window the focus comes from, for `stepped_into_tree`
  if _augroup then au.del_group(_augroup) end
  _augroup = au.group("filetree_auto_reveal", true)
  _left_float = false
  au.acmd("WinLeave", {
    group = _augroup,
    desc = "[filetree] Remember whether the window that is left is a floating one",
    callback = function()
      _left_float = vim.api.nvim_win_get_config(0).relative ~= ""
    end,
  })
end

function M.teardown()
  bufevents.unregister("auto_reveal")
  if _augroup then
    au.del_group(_augroup)
    _augroup = nil
  end
  _left_float = false
  _adapter = nil
  _resolve_target_dir = nil
  _paused_until = 0
  _tree_pause_until = 0
  _last_editor_path = {}
  if _debounce then
    if _debounce then _debounce.cancel() end
    _debounce = nil
  end
end

return M
