# filetree.nvim — Autocmds

filetree.nvim creates autocmds in two categories:

1. **Keymap setup** — a single `FileType` autocmd (`util.tree_attach`, augroup
   `filetree_tree_attach`) that dispatches to every enabled feature's
   `on_attach(buf)` callback. Every feature with a `keymap*` config field
   registers one of these instead of creating its own `FileType` autocmd.
   Dispatch is deferred with `vim.schedule()` so callbacks fire after the
   adapter (e.g. neotree) finishes its own render-time keymap setup.

2. **Behavioral** — autocmds that drive feature logic (reveal, cwd sync, etc.).
   Listed in the table below.

---

## Behavioral autocmds per feature

| Feature | Event(s) | Trigger | Disable |
|---------|---------|---------|---------|
| `auto_reveal` | `BufEnter`, `WinEnter` | Reveal current file in tree on buffer switch, and on entering the tree window (`sync_on_enter`) | `enabled = false` or `autocmds = { auto_reveal = false }` |
| `cwd_sync` | `BufEnter`, `DirChanged` | Sync Vim cwd to current node's directory | `enabled = false` or `autocmds = { cwd_sync = false }` |
| `current_hl` | `BufEnter`, `CursorMoved` | Highlight current-file node in tree | `enabled = false` or `autocmds = { current_hl = false }` |
| `cursor_hide` | `BufEnter`, `WinEnter`, `BufLeave`, `WinLeave` | Hide block cursor in tree window; restore on leave | `enabled = false` or `autocmds = { cursor_hide = false }` |
| `window_style` | tree-attach, `BufWinEnter`, `WinEnter` (statusline); `ColorScheme` (highlights_isolate) | Blank statusline (on by default) / isolate tree highlights (opt-in) in tree windows | `enabled = false` or `statusline = false` / `highlights_isolate = false` or `autocmds = { window_style = false }` |
| `preview` | `BufLeave`, `WinLeave`, `CursorMoved` | Auto-close preview float on leave; live-update on cursor move | `enabled = false` or `autocmds = { preview = false }` |
| `git_status` | `BufWritePost`, `FocusGained`, `CursorMoved` (re-render only, no requery) | Refresh git decorations after write / focus return | `enabled = false` or `autocmds = { git_status = false }` |
| `file_watcher` | tree-attach (start watch), `DirChanged` (re-watch) | `uv.fs_event` watch on the tree root; refreshes on filesystem change | `enabled = false` or `autocmds = { file_watcher = false }` |
| `session` | `VimLeavePre`, `BufHidden` (tree) | Auto-save/restore project session | `auto_save = false` / `auto_restore = false` or `autocmds = { session = false }` |
| `lsp_diagnostics` | `DiagnosticChanged`, `BufEnter`, `BufWritePost` | Refresh diagnostic decorations | `enabled = false` or `autocmds = { lsp_diagnostics = false }` |
| `breadcrumbs` | `CursorMoved`, `BufEnter`, `WinClosed` (float mode only) | Update winbar/float/statusline breadcrumb | `enabled = false` or `autocmds = { breadcrumbs = false }` |
| `watcher_quarantine` | none — patches `vim.notify` and neo-tree's `fs_watch.watch_folder` callback directly, no autocmds registered | Suppresses EPERM watcher noise during operations | `enabled = false` |
| `opened_sync` | `BufAdd`, `BufDelete`, `BufWipeout`, `BufWinEnter`, `BufWinLeave`; on the own tree also `BufWritePost` and a change of `modified` (`BufModifiedSet`, or `OptionSet modified` on Neovim 0.13+) | Debounced redraw to keep "opened files" decoration in sync (deliberately not `BufEnter` — too chatty) | `enabled = false` (adapter must expose `redraw`) or `autocmds = { opened_sync = false }` |
| `size_info` | `BufEnter`, `CursorHold` | Renders size column on tree entry; refreshes (incl. async `du`/PowerShell dir-size queries) while cursor rests | `enabled = false` or `autocmds = { size_info = false }` |
| `link_marker` | `BufEnter`, `CursorMoved` (debounced) | Draws the tree's symlink sign; redraws on enter and while navigating | `enabled = false` or `autocmds = { link_marker = false }` |
| `no_name_guard` | `BufWinEnter` (single buf/win pair), `BufAdd`+`BufDelete`+`BufWipeout` (swept across all windows) | Redirects a stray `[No Name]` window/buffer to a real named buffer | `enabled = false` or `autocmds = { no_name_guard = false }` |
| `layout_guard` | `BufDelete`, `BufWipeout`, `WinClosed` | Opens a new empty split if only the tree window remains, so the user is never trapped inside it | `enabled = false` or `autocmds = { layout_guard = false }` |
| `auto_resize` | `VimResized`, tree-attach (apply on open/focus) | Recomputes target width from breakpoints and resizes the tree window | `enabled = false` (opt-in, default off) or `autocmds = { auto_resize = false }` |
| `ignore_list` (dim fallback) | `BufEnter`, `TextChanged` | Dims (Comment-highlight) lines matching the ignore list — **non-neotree adapters only** | `enabled = false` or `autocmds = { ignore_list = false }` |
| `cwd_mode` | `WinEnter`, `BufWinEnter`, `WinClosed`, `TabEnter` | Keeps the cwd-mode badge on the tree window | `enabled = false` or `autocmds = { cwd_mode = false }` |
| `sidebar_guard` | `BufWinEnter` | Keeps the tree in its sidebar (neo-tree only) | `enabled = false` or `autocmds = { sidebar_guard = false }` |
| `close_on_open` | `WinLeave`, `BufWinEnter` | Close the tree after a file was opened from it | `enabled = false` or `autocmds = { close_on_open = false }` |
| `broken_link_notify` | `BufNewFile` | Warn about a dangling symlink behind an empty buffer | `enabled = false` or `autocmds = { broken_link_notify = false }` |
| `kit_slot` | `BufWinEnter`, `WinEnter`, `WinClosed` | Share the sidebar slot with `ui.kit` sidebars | `enabled = false` or `autocmds = { kit_slot = false }` |
| `marks` | `BufEnter`, `BufWritePost` | Re-draw the node marks | `enabled = false` or `autocmds = { marks = false }` |
| `copy_move` | `BufEnter` (tree) | Re-draw the copy/cut clipboard marks | `enabled = false` or `autocmds = { copy_move = false }` |
| `path_copy` | `WinLeave`, `WinClosed` | Remembers the window used last, for the line number of a copied path | `enabled = false` |
| own tree (`adapter = "native"`) | `ColorScheme`, `WinResized`, `WinScrolled`, `WinClosed`, `WinNew`; `BufEnter` with netrw replacement | Highlights, redraw, size of a docked tree; a folder opened as a buffer shows the tree | adapter other than `native` |
| integrations | `User FileopsChanged` (own tree), `User ReplacerDone`, `User FiletreeFsChanged`, `User GitsuiteBranchSwitched`, `User GitsuiteConflictsResolved`, `User FiletreeRoots` | Re-read folders and refresh git and diagnostic decorations after others changed files | none (the event never fires without its sender) |

---

## Events this plugin fires

`User` autocommands; any number of listeners, nothing to register.

| Event | When | `ev.data` |
|---|---|---|
| `FiletreeAttached` | A tree buffer is set up and every feature has bound its keys | `{ buf }` |
| `FiletreeChanged` | A file operation of filetree (create, move, copy, delete) | `{ op, from, to }` |
| `FiletreeFsChanged` | The own tree's watcher saw the disk change | `{ dirs }` |
| `FiletreeRoots` | The folders the own tree shows changed | `{ roots }` |
| `FiletreeView` | The own tree switched its view (files, buffers, git, ...) | `{ buf, view }` |
| `FiletreeCwdModeChanged` | The cwd mode or its pinned path changed | none |

---

## Disabling autocmds

### Disable a specific feature's behavioral autocmds

Use the top-level `autocmds` table. It sets `autocmds_enabled = false` on the
named feature: the feature stays enabled, with its keys and commands, but does
nothing by itself (no autocommands, and nothing it would start when the tree
opens). Cleaning up after its own windows and highlights stays, and so does
ending a buffer-mode preview when the tree is left.

The names are the features of the table above with `autocmds = { … }` in their
row. `features.<name>.autocmds_enabled`, when set, wins over the top-level
table. Any other name is reported once per session and ignored.

```lua
require("filetree").setup({
  autocmds = {
    auto_reveal = false,   -- no auto-reveal on BufEnter
    cwd_sync    = false,   -- no cwd tracking
  },
  features = {
    auto_reveal = { enabled = true },  -- feature still active, just no autocmd
  },
})
```

### Disable an entire feature

Set `enabled = false` in the feature config. This skips setup entirely,
including all autocmds and keymaps:

```lua
require("filetree").setup({
  features = {
    auto_reveal = { enabled = false },
  },
})
```

### Delete autocmds after setup

If you need to remove filetree autocmds at runtime (e.g. in a toggle function),
use the Neovim API. The tree-attach keymap-setup autocmd fires once per tree
buffer and its per-feature callbacks are not persistent — only behavioral
autocmds stay active.

```lua
-- Example: disable auto_reveal at runtime
local ft = require("filetree").feature("auto_reveal")
if ft and ft.teardown then ft.teardown() end
```

---

## FileType patterns

The tree-attach dispatcher matches the active adapter's declared `filetypes`
(falling back to the full set below when an adapter doesn't declare any):

| Adapter | FileType |
|---------|---------|
| neotree | `neo-tree` |
| nvimtree | `NvimTree` |
| netrw | `netrw` |
| oil | `oil` |
| mini.files | `minifiles` |
