# filetree.nvim — Binding Cheatsheet

The entry point to every keymap, `:Filetree` sub-command and autocommand this
plugin registers.

filetree.nvim carries more bindings than fits one readable page, so the detail
lives in three files next to this one. This page is the map: what exists, where
it is documented, and the handful of facts that are easy to get wrong.

| Surface | Detail page | Count |
| --- | --- | --- |
| Keymaps | [`BINDINGS/KEYMAPS.md`](BINDINGS/KEYMAPS.md) | 86 tree-buffer keys across 43 features (plus 4 global keys of the opt-in `tree_toggle` and 2 of the opt-in `quickpick`) |
| User commands | [`BINDINGS/USERCOMMANDS.md`](BINDINGS/USERCOMMANDS.md) | one `:Filetree` composer |
| Autocommands | [`BINDINGS/AUTOCMDS.md`](BINDINGS/AUTOCMDS.md) | one shared attach autocmd, then the behavioural groups [below](#autocommands) |

**Machine-readable:** [`docs/BINDINGS.lua`](BINDINGS.lua) returns the same data
as a table (`require("filetree.bindings").catalog()`), read straight from
`lua/filetree/bindings/` and the command dispatcher — so it cannot drift from
what actually runs. Inspect it live with:

```vim
:lua vim.print(require("filetree.bindings").catalog())
```

## Table of content

  - [What is bound where](#what-is-bound-where)
    - [Keymaps](#keymaps)
    - [User commands](#user-commands)
    - [Autocommands](#autocommands)
  - [Keymap prefixes at a glance](#keymap-prefixes-at-a-glance)
  - [Known conflicts](#known-conflicts)
  - [Remapping and disabling](#remapping-and-disabling)
  - [The `?` cheatsheet](#the--cheatsheet)

---

## What is bound where

### Keymaps

**Keymaps are buffer-local to the tree window.** They are not global keys: they
exist only while the cursor is in the tree, which is why a single letter like
`d`, `r` or `a` is safe here and would not be anywhere else.

They are registered by **one** shared `FileType` autocommand
(`util.tree_attach`, augroup `filetree_tree_attach`) that dispatches to every
enabled feature's `on_attach(buf)`. No feature creates its own attach
autocommand. Dispatch is deferred with `vim.schedule()` so the callbacks land
after the adapter (neo-tree and friends) has finished its own render-time
keymap setup.

The own tree (`adapter = "native"`) has two more when
[`native.ai`](FEATURES/AI.md) is on and ai.nvim is installed (none otherwise);
both go through its action table like every other key:

| Key | Action | Option |
| --- | --- | --- |
| `<leader>at` | `ai.ask`: ask the tree in words; the sentence becomes actions of the tree | `native.ai.keys.ask` |
| `<leader>aT` | `ai.listen`: speak to the tree, until a pause (again: stop); only with a recorder and media.nvim. The microphone at the right end of the view bar does the same | `native.ai.keys.listen` |

### User commands

**Commands are global.** There is exactly one: `:Filetree`, built with
`lib.nvim.bindings.usercmd.composer`, with sub-command dispatch and tab completion at
every level. `:Ft` is registered as an alias out of the box — `:Ft marks show`
is `:Filetree marks show`. Both the name and the aliases are configurable via
`setup({ command = … })`.

### Autocommands

**Behavioural autocommands** are the second category: reveal, cwd sync, git
refresh, diagnostics, breadcrumbs and so on. Each belongs to a feature and each
can be switched off individually through the top-level `autocmds` table.

To see what is actually registered — with the file and line it came from —
ask the plugin instead of a document:

```lua
vim.print(require("filetree.bindings.autocmds").lines())     -- one line each
vim.print(require("filetree.bindings.autocmds").by_event())  -- grouped by event
```

That is read back from `lib.nvim.bindings.autocmd`'s record of what it
created, not maintained by hand. The hand-written version of this list used
to claim fourteen entries against forty-six real ones.

The groups, by augroup (the per-feature detail and the switches to turn each
off are in [`BINDINGS/AUTOCMDS.md`](BINDINGS/AUTOCMDS.md)):

| Group | Events | Purpose |
| --- | --- | --- |
| `filetree_tree_attach` | FileType | The one shared attach: run every feature's `on_attach` for a new tree buffer |
| `filetree_bufevents` | BufEnter, BufWritePost, TextChanged, WinEnter | One shared dispatcher for the buffer-lifecycle events; features register handlers with it instead of owning an autocmd each |
| `filetree_adapter_keymaps` | FileType | Apply `adapter_keymaps` to the tree buffer |
| `filetree_auto_resize` | VimResized | Re-apply the tree width breakpoint after a terminal resize |
| `filetree_auto_reveal` | WinLeave | Remember whether the window that is left is a float |
| `filetree_breadcrumbs` | CursorMoved, WinClosed | Update the breadcrumb (winbar, float or statusline) for the node under the cursor |
| `filetree_broken_link_notify` | BufNewFile | Warn when a just-opened buffer is the target of a broken symlink |
| `filetree_buffer_cache` | BufDelete | Drop a deleted buffer from the buffer cache |
| `filetree_close_on_open` | WinLeave, BufWinEnter | Close the tree after a file was opened from it |
| `filetree_current_hl` | ColorScheme | Rebuild the current-file highlight groups |
| `filetree_cursor_hide` | BufLeave, WinClosed, WinLeave | Restore the block cursor when leaving the tree window |
| `filetree_cwd_mode` | BufWinEnter, TabEnter, WinClosed, WinEnter | Move the cwd-mode badge to wherever the tree window now is |
| `filetree_cwd_sync` | VimEnter | Sync the working directory once at startup (later changes come through the dispatcher) |
| `filetree_file_watcher` | DirChanged | Re-watch the new tree root after the cwd changed |
| `filetree_git_status` | BufWritePost, CursorMoved, FocusGained, User | Refresh git decorations after a write, on focus, or when another plugin reports a change |
| `filetree_kit_slot` | BufWinEnter, WinClosed, WinEnter | Tell the kit sidebar slots that the tree appeared or went away |
| `filetree_layout_guard` | BufDelete, BufWipeout, WinClosed | Open an empty split when only the tree window remains |
| `filetree_link_marker` | CursorMoved | Follow the cursor for the symlink markers |
| `filetree_lsp_diagnostics` | DiagnosticChanged, User | Refresh the diagnostic decorations in the tree |
| `filetree_no_name_guard` | BufAdd, BufDelete, BufWinEnter, BufWipeout | Redirect a stray `[No Name]` window or buffer to a real named buffer |
| `filetree_opened_sync` | BufAdd, BufDelete, BufWinEnter, BufWinLeave, BufWipeout, and where the own tree shows the marks BufWritePost, BufModifiedSet, User | Re-draw the open-file and unsaved markers |
| `filetree_path_copy` | WinClosed, WinLeave | Remember the window used last, for the line of a copied path |
| `filetree_preview` | BufLeave, CursorMoved, WinLeave | Close the preview float on leave; live-update it on cursor move |
| `filetree_session` | BufHidden, VimLeavePre | Auto-save the project session when the tree hides or Neovim exits |
| `filetree_sidebar_guard` | BufWinEnter | Keep the tree in its sidebar; send foreign buffers to an editor window |
| `filetree_size_info` | CursorHold, CursorMoved, WinScrolled | Keep the size column current |
| `filetree_window_style` | BufWinEnter, ColorScheme, WinEnter | Apply the tree window style (blank statusline, isolated highlights) |

Groups that exist only while something is open or running:

| Group | Events | Lives while |
| --- | --- | --- |
| `filetree_quickpick` | BufDelete, BufWipeout, TabLeave, VimResized, WinClosed, WinLeave, WinResized, WinScrolled | the `quickpick` mode is on |
| `filetree_rename_batch_<buf>` | BufDelete, BufWriteCmd | a batch-rename buffer is open |
| `filetree_asset_picker_<win>` | CursorMoved, VimResized, WinLeave, WinScrolled | the asset picker of `trash` is open |
| `filetree_refs_picker_qf` | WinClosed, WinEnter | a list of references waits in the quickfix window |

Integrations and process cleanup:

| Group | Events | Purpose |
| --- | --- | --- |
| `filetree_neotree_late_install` | FileType | Install the neo-tree render hook once a lazy neo-tree shows its first buffer |
| `filetree_neotree_popup_search` | FileType | Give `/` back its native search in neo-tree's help popup |
| `filetree_replacer_done` | User `ReplacerDone` | Read the trees again after a replacer.nvim run |
| `FiletreeContextMenuHlFallback` | CursorMoved | Highlight fallback of the context menu |
| `FiletreeTrashGuard` | VimLeavePre | Wait for the Recycle Bin before Neovim exits |
| `filetree_slices` | VimLeavePre | Finish a paste or a reference update that is still under way |
| `filetree.grep_in_dir`, `filetree.refs.scan.rg`, `filetree.live_procs`, `filetree.helper.build` | VimLeavePre | Stop external processes that are still running |

The own tree (`adapter = "native"`) creates its groups with the plain
`nvim_create_augroup`, so they are not part of the read-back above:

| Group | Events | Purpose |
| --- | --- | --- |
| `filetree_native_view` | BufLeave, BufWipeout, ColorScheme, CursorMoved, WinClosed, WinLeave, WinNew, WinResized, WinScrolled | The tree buffers and their windows |
| `filetree_native_actions` | User `FiletreeAttached`, `FiletreeChanged` | Fill the action table; read changed folders again |
| `filetree_native_explorer` | User `FileopsChanged` | Read the folder of a fileops.nvim operation again |
| `filetree_native_netrw` | BufEnter | Take over directory buffers from netrw |
| `filetree_files_section_<n>` | User `FiletreeChanged` | Follow renames and moves in the files section |
| `filetree_source_buffers_<n>` | BufAdd, BufDelete, BufFilePost, BufWipeout, BufWritePost, TermClose, TermOpen | The buffers view, while subscribed |
| `filetree_source_diagnostics_<n>` | DiagnosticChanged | The diagnostics view, while subscribed |
| `filetree_source_git_<n>` | BufWritePost, FocusGained, User | The git view, while subscribed |
| `filetree_source_symbols_<n>` | BufEnter, BufWipeout, BufWritePost, CursorMoved, InsertLeave, LspAttach, LspDetach, TextChanged | The symbols view, while subscribed |

## Keymap prefixes at a glance

Enough to predict where a key lives without opening the full table:

| Prefix | Meaning | Examples |
| --- | --- | --- |
| `[` / `]` | Paired copy/navigation actions — `[` for the "absolute/upper" variant, `]` for the "relative/lower" one | `[a`/`]a` path, `[R`/`]R` project root, `[f`/`]f` file list, `[m`/`]m` mark all/unmark all, `[g`/`]g` previous/next git-changed entry. Two paths have no counterpart and so stand alone: `]b` (relative to the open buffer) and `[e` (`$REPOS_DIR/…` or `$NVIM_CONFIG_DIR/…`) |
| `<leader>` | The few actions that open a panel or reach outside the tree | `<leader>ms` marks list, `<leader>mi` invert marks, `<leader>fd` find a directory, `<leader>th` trash history, `<leader>rb` batch rename, `<leader>fm` file manager, `<leader>sm` system open, `<leader>.` run in terminal |
| `s` | Open the node somewhere else | `sg` vsplit, `sv` split, `st` tab |
| `t` | Force pickers.nvim specifically, where a generic key already exists | `tf` find, `tg` grep |
| bare letters | The everyday node operations | `a` create, `r` rename, `d` trash, `M` move, `c`/`x`/`p` copy/cut/paste, `D` diff, `I` info |

## Known conflicts

Three are known and documented rather than silently resolved, because each has a
legitimate other owner (a filetree key shadowing one of neo-tree's own). Two
features of filetree never share a key by default; if you configure them onto
one, `:Filetree keys` lists the clash and offers free alternatives:

| Keys | Colliding owners | Resolution |
| --- | --- | --- |
| `/` | `filter` vs. neo-tree's own fuzzy finder | Remap `filter.keymap` if you want neo-tree's search back |
| `i` | `shell_run` vs. neo-tree's built-in `i` (node info) | filetree's `node_info` on `I` is the better one; noop neo-tree's `i` via `adapter_keymaps` |
| `m` | `marks` vs. neo-tree's built-in `m` (move) | filetree binds marking; its own `M` does the move *and* updates references |

`adapter_keymaps` is the escape hatch for the adapter's own keys:
`["i"] = false` maps it to `<Nop>`, a string value remaps it. The overrides are
applied after the adapter's buffer-local keymaps are in place.

## Remapping and disabling

Three levels, from broad to narrow:

```lua
require("filetree").setup({
  -- 1. globally, by key: rename or drop any key across all features
  keymaps = {
    ["gs"]    = "<leader>gs",  -- live_search: gs → <leader>gs
    ["<leader>mc"] = false,    -- marks.keymap_clear: gone
  },

  -- 2. per feature: set the field directly
  features = {
    live_search = { enabled = true, keymap = "<leader>gs" },
  },

  -- 3. per adapter key: noop or remap what neo-tree binds itself
  adapter_keymaps = { ["i"] = false },
})
```

A field set under `features.<name>` wins over the top-level `keymaps`, which wins
over the default; `false` switches a key off
([details](BINDINGS/KEYMAPS.md#remapping-keys)).

Behavioural autocommands are switched off by feature name:

```lua
require("filetree").setup({
  autocmds = { auto_reveal = false, cwd_sync = false },
})
```

The feature stays enabled, with its keys and commands
([names and rules](BINDINGS/AUTOCMDS.md#disabling-autocmds)).

## The `?` cheatsheet

`?` opens filetree's own paged cheatsheet on every adapter, neo-tree included. It
reads what is actually bound (filetree's keys from the registry, everything else
from the buffer), in pages: filetree keys, other keys (the adapter's and other
plugins'), commands, and -- only when two actions claim one key -- conflicts.
`<Tab>` turns the page. See
[the cheatsheet section](BINDINGS/KEYMAPS.md#the--cheatsheet-per-source-keys-conflicts).

`:Filetree keys` resolves a key two actions claim: it recommends free alternatives
and moves the action you pick.
