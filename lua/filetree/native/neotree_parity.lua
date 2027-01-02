---@module 'filetree.native.neotree_parity'
---@brief Every neo-tree window/filesystem/buffers mapping against the key of the own tree that answers it.
---@description
--- Pure data, read by `docs/native-neotree-parity.md` (the same rows, for people) and by
--- `TESTS/native_parity_spec.lua`, which compares it with a real native tree: every key bound on the
--- tree buffer has a row, and every row names a key that is bound. A native key that appears or
--- vanishes without a row here fails that test.
---
--- A row: `neo` (neo-tree's key), `cmd` (its command), `scope` (`window`|`filesystem`|`buffers`|
--- `fuzzy`), `status` and, where the own tree answers it, `native` (a key, or a list of keys, as bound
--- on the tree buffer; `<leader>` stands for the leader). `status`:
--- - `same`: the same key does the same
--- - `moved`: the own tree does it on another key (or by another route, said in `note`)
--- - `missing`: the own tree has nothing for it (`task` names the task that tracks it)
--- - `n/a`: it has no meaning here (the own tree has no such window or mode)
--- A row without `neo` is a key only the own tree has (`own`).

local M = {}

---@class Filetree.Parity.Row
---@field neo? string
---@field cmd? string
---@field scope? string
---@field status string
---@field native? string|string[]
---@field where? "buffer"|"global"  Default buffer; a global key is not bound on the tree buffer.
---@field note? string
---@field task? string

---@type Filetree.Parity.Row[]
M.rows = {
  -- ── window.mappings ──────────────────────────────────────────────────────
  {
    neo = "<C-s>",
    cmd = "quick_jump",
    scope = "window",
    status = "moved",
    native = "<leader>;",
    where = "global",
    note = "quickpick (opt-in): numbers the visible entries",
  },
  {
    neo = "<Tab>",
    cmd = "select",
    scope = "window",
    status = "moved",
    native = "m",
    note = "toggle mark; `<Tab>` is the preview",
  },
  {
    neo = "<C-S-i>",
    cmd = "invert_selection",
    scope = "window",
    status = "moved",
    native = "<leader>mi",
    note = "inverts the marks of the visible nodes",
  },
  {
    neo = "<C-;>",
    cmd = "clear_selection",
    scope = "window",
    status = "moved",
    native = "<leader>mc",
  },
  { neo = "<space>", cmd = "toggle_node", scope = "window", status = "moved", native = "o" },
  {
    neo = "<2-LeftMouse>",
    cmd = "open",
    scope = "window",
    status = "same",
    native = "<2-LeftMouse>",
  },
  { neo = "<cr>", cmd = "open", scope = "window", status = "same", native = "<CR>" },
  { neo = "<esc>", cmd = "cancel", scope = "window", status = "same", native = "<Esc>" },
  { neo = "P", cmd = "toggle_preview", scope = "window", status = "moved", native = "<Tab>" },
  {
    neo = "<C-f>",
    cmd = "scroll_preview",
    scope = "window",
    status = "moved",
    native = "<PageDown>",
  },
  {
    neo = "<C-b>",
    cmd = "scroll_preview",
    scope = "window",
    status = "moved",
    native = "<PageUp>",
  },
  {
    neo = "l",
    cmd = "focus_preview",
    scope = "window",
    status = "moved",
    native = "<S-Tab>",
    note = "moves the cursor into the open preview; `l` opens the folder or file",
  },
  { neo = "S", cmd = "open_split", scope = "window", status = "moved", native = "sv" },
  { neo = "s", cmd = "open_vsplit", scope = "window", status = "moved", native = "sg" },
  { neo = "t", cmd = "open_tabnew", scope = "window", status = "moved", native = "st" },
  { neo = "w", cmd = "open_with_window_picker", scope = "window", status = "moved", native = "sw" },
  { neo = "C", cmd = "close_node", scope = "window", status = "same", native = "C" },
  { neo = "z", cmd = "close_all_nodes", scope = "window", status = "same", native = "z" },
  { neo = "R", cmd = "refresh", scope = "window", status = "same", native = "R" },
  { neo = "a", cmd = "add", scope = "window", status = "same", native = "a" },
  {
    neo = "A",
    cmd = "add_directory",
    scope = "window",
    status = "moved",
    native = "a",
    note = "a name ending in `/` makes a folder; `A` is create-from-template",
  },
  {
    neo = "d",
    cmd = "delete",
    scope = "window",
    status = "same",
    native = "d",
    note = 'moves to the trash (`trash.mode = "permanent"` deletes)',
  },
  { neo = "T", cmd = "trash", scope = "window", status = "moved", native = "d" },
  {
    neo = "u",
    cmd = "undo",
    scope = "window",
    status = "moved",
    native = "U",
    note = "undo the last trash",
  },
  {
    neo = "U",
    cmd = "restore_from_trash",
    scope = "window",
    status = "moved",
    native = "<leader>th",
    note = "the trash history",
  },
  { neo = "r", cmd = "rename", scope = "window", status = "same", native = "r" },
  {
    neo = "y",
    cmd = "copy_to_clipboard",
    scope = "window",
    status = "moved",
    native = "c",
    note = "`c` stages a copy, `p` pastes",
  },
  { neo = "x", cmd = "cut_to_clipboard", scope = "window", status = "same", native = "x" },
  { neo = "p", cmd = "paste_from_clipboard", scope = "window", status = "same", native = "p" },
  { neo = "<C-r>", cmd = "clear_clipboard", scope = "window", status = "moved", native = "X" },
  {
    neo = "c",
    cmd = "copy",
    scope = "window",
    status = "moved",
    native = "c",
    note = "stage the copy, paste it on the target folder",
  },
  { neo = "m", cmd = "move", scope = "window", status = "moved", native = "M" },
  {
    neo = "e",
    cmd = "toggle_auto_expand_width",
    scope = "window",
    status = "moved",
    native = "e",
    note = "cycles three widths",
  },
  { neo = "q", cmd = "close_window", scope = "window", status = "same", native = "q" },
  { neo = "?", cmd = "show_help", scope = "window", status = "same", native = "?" },
  { neo = "<", cmd = "prev_source", scope = "window", status = "moved", native = "!" },
  { neo = ">", cmd = "next_source", scope = "window", status = "moved", native = '"' },
  -- ── filesystem.window.mappings ───────────────────────────────────────────
  { neo = "H", cmd = "toggle_hidden", scope = "filesystem", status = "same", native = "H" },
  { neo = "/", cmd = "fuzzy_finder", scope = "filesystem", status = "same", native = "/" },
  {
    neo = "D",
    cmd = "fuzzy_finder_directory",
    scope = "filesystem",
    status = "moved",
    native = "<leader>fd",
    note = "picks a directory below the root and reveals it; `D` is the diff",
  },
  {
    neo = "#",
    cmd = "fuzzy_sorter",
    scope = "filesystem",
    status = "n/a",
    note = "the filter ranks its matches itself",
  },
  {
    neo = "f",
    cmd = "filter_on_submit",
    scope = "filesystem",
    status = "moved",
    native = "/",
    note = "`f` finds files from the node",
  },
  { neo = "<C-x>", cmd = "clear_filter", scope = "filesystem", status = "moved", native = "<C-C>" },
  {
    neo = "<bs>",
    cmd = "navigate_up",
    scope = "filesystem",
    status = "moved",
    native = "-",
    note = "`<BS>` goes back in the root history",
  },
  {
    neo = ".",
    cmd = "set_root",
    scope = "filesystem",
    status = "moved",
    native = "gp",
    note = "locks the cwd on the folder",
  },
  {
    neo = "[g",
    cmd = "prev_git_modified",
    scope = "filesystem",
    status = "moved",
    native = "[g",
    note = "jumps to the previous git-changed entry, wrapping",
  },
  {
    neo = "]g",
    cmd = "next_git_modified",
    scope = "filesystem",
    status = "moved",
    native = "]g",
    note = "jumps to the next git-changed entry, wrapping",
  },
  { neo = "i", cmd = "show_file_details", scope = "filesystem", status = "moved", native = "I" },
  {
    neo = "b",
    cmd = "rename_basename",
    scope = "filesystem",
    status = "moved",
    native = "r",
    note = "`r` renames; the stem is selected",
  },
  {
    neo = "o",
    cmd = "show_help (order by)",
    scope = "filesystem",
    status = "moved",
    native = "<leader>so",
  },
  {
    neo = "oc",
    cmd = "order_by_created",
    scope = "filesystem",
    status = "moved",
    native = "<leader>so",
    note = "`<leader>so` steps through the criteria",
  },
  {
    neo = "od",
    cmd = "order_by_diagnostics",
    scope = "filesystem",
    status = "moved",
    native = "<leader>od",
    note = "worst LSP diagnostic first; again: back to the name",
  },
  {
    neo = "og",
    cmd = "order_by_git_status",
    scope = "filesystem",
    status = "moved",
    native = "<leader>og",
    note = "worst git status first; again: back to the name",
  },
  {
    neo = "om",
    cmd = "order_by_modified",
    scope = "filesystem",
    status = "moved",
    native = "<leader>so",
  },
  {
    neo = "on",
    cmd = "order_by_name",
    scope = "filesystem",
    status = "moved",
    native = "<leader>so",
  },
  {
    neo = "os",
    cmd = "order_by_size",
    scope = "filesystem",
    status = "moved",
    native = "<leader>so",
  },
  {
    neo = "ot",
    cmd = "order_by_type",
    scope = "filesystem",
    status = "moved",
    native = "<leader>so",
  },
  -- ── buffers.window.mappings (the buffers view; its own keys are source actions) ──
  {
    neo = "d",
    cmd = "buffer_delete",
    scope = "buffers",
    status = "moved",
    native = "dd",
    where = "global",
    note = "action of the buffers view, not bound in the files view",
  },
  {
    neo = "bd",
    cmd = "buffer_delete",
    scope = "buffers",
    status = "moved",
    native = "dd",
    where = "global",
  },
  -- ── filesystem.window.fuzzy_finder_mappings (inside the filter prompt) ───
  {
    neo = "<down>",
    cmd = "move_cursor_down",
    scope = "fuzzy",
    status = "n/a",
    note = "the filter has no list window to move in",
  },
  { neo = "<up>", cmd = "move_cursor_up", scope = "fuzzy", status = "n/a", note = "see <down>" },
  {
    neo = "<S-CR>",
    cmd = "close_keep_filter",
    scope = "fuzzy",
    status = "n/a",
    note = "the prompt keeps the filter on <CR>",
  },
  {
    neo = "<C-CR>",
    cmd = "close_clear_filter",
    scope = "fuzzy",
    status = "n/a",
    note = "`<C-C>` clears it",
  },
  -- ── keys only the own tree binds (no neo-tree counterpart) ───────────────
  { status = "own", native = "+" },
  { status = "own", native = "<2-RightMouse>" },
  { status = "own", native = "<3-RightMouse>" },
  { status = "own", native = "<4-RightMouse>" },
  { status = "own", native = "<RightMouse>" },
  { status = "own", native = "<C-CR>" },
  { status = "own", native = "<C-N>" },
  { status = "own", native = "<C-P>" },
  { status = "own", native = "<C-S>" },
  { status = "own", native = "<LeftMouse>" },
  { status = "own", native = "<M-C-CR>" },
  { status = "own", native = "<M-s>" },
  { status = "own", native = "<S-CR>" },
  { status = "own", native = "B" },
  { status = "own", native = "E" },
  { status = "own", native = "L" },
  { status = "own", native = "O" },
  { status = "own", native = "W" },
  { status = "own", native = "g<BS>" },
  { status = "own", native = "gM" },
  { status = "own", native = "gP" },
  { status = "own", native = "gb" },
  { status = "own", native = "gm" },
  { status = "own", native = "go" },
  { status = "own", native = "gr" },
  { status = "own", native = "gs" },
  { status = "own", native = "gy" },
  { status = "own", native = "gz" },
  { status = "own", native = "[F" },
  { status = "own", native = "[M" },
  { status = "own", native = "[R" },
  { status = "own", native = "[a" },
  { status = "own", native = "[e" },
  { status = "own", native = "[f" },
  { status = "own", native = "[m" },
  { status = "own", native = "[s" },
  { status = "own", native = "]F" },
  { status = "own", native = "]M" },
  { status = "own", native = "]R" },
  { status = "own", native = "]a" },
  { status = "own", native = "]b" },
  { status = "own", native = "]f" },
  { status = "own", native = "]m" },
  { status = "own", native = "]s" },
  { status = "own", native = "<leader>." },
  { status = "own", native = "<leader>fm" },
  { status = "own", native = "<leader>ms" },
  { status = "own", native = "<leader>rb" },
  { status = "own", native = "<leader>sO" },
  { status = "own", native = "<leader>sm" },
  { status = "own", native = "<leader>sp" },
  { status = "own", native = "D" },
  { status = "own", native = "i" },
  { status = "own", native = "MI" },
  { status = "own", native = "ML" },
  { status = "own", native = "MM" },
  { status = "own", native = "MR" },
  { status = "own", native = "rq" },
  { status = "own", native = "tf" },
  { status = "own", native = "tg" },
  { status = "own", native = "w" },
  { status = "own", native = "f" },
  { status = "own", native = "l" },
  { status = "own", native = "h" },
  { status = "own", native = "A" },
  { status = "own", native = "P" },
  { status = "own", native = "<BS>" },
}

---Every native key a row names, as a set.
---@param opts? { global: boolean? }  Include the keys that are not bound on the tree buffer.
---@return table<string, true>
function M.native_keys(opts)
  local out = {}
  for _, row in ipairs(M.rows) do
    if row.native and (row.where ~= "global" or (opts and opts.global)) then
      local own = row.native
      local list = type(own) == "string" and { own } or own --[=[@as string[]]=]
      for _, key in ipairs(list) do
        out[key] = true
      end
    end
  end
  return out
end

return M
