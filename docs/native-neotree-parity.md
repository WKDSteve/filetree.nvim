# Native tree: neo-tree mappings, one by one

Every default mapping of neo-tree's `window`, `filesystem` and `buffers` tables (checked against
`neo-tree/defaults.lua`) and the key of the own tree (`adapter = "native"`) that answers it. The rows
are data in `lua/filetree/native/neotree_parity.lua`; `TESTS/native_parity_spec.lua` compares them with
a real native tree, so a key that appears or vanishes there fails the test until its row is changed.
Adapter and user additions to neo-tree's mappings are the feature keys of
[BINDINGS/KEYMAPS.md](BINDINGS/KEYMAPS.md): those are the `own` rows below.

`same`: the same key does the same. `moved`: another key (or route, see Note). `missing`: nothing yet,
tracked by the task named. `n/a`: no meaning on the own tree.

| neo-tree | Command | Scope | Status | Native | Note |
| --- | --- | --- | --- | --- | --- |
| `<C-s>` | `quick_jump` | window | moved | `<leader>;` | quickpick (opt-in): numbers the visible entries; not bound on the files tree buffer |
| `<Tab>` | `select` | window | moved | `m` | toggle mark; `<Tab>` is the preview |
| `<C-S-i>` | `invert_selection` | window | missing | - | task `filetree.nvim/native-tree-keys-missing-from-the-neo-tree-audit-invert` |
| `<C-;>` | `clear_selection` | window | moved | `<leader>mc` |  |
| `<space>` | `toggle_node` | window | moved | `o` |  |
| `<2-LeftMouse>` | `open` | window | same | `<2-LeftMouse>` |  |
| `<cr>` | `open` | window | same | `<CR>` |  |
| `<esc>` | `cancel` | window | same | `<Esc>` |  |
| `P` | `toggle_preview` | window | moved | `<Tab>` |  |
| `<C-f>` | `scroll_preview` | window | moved | `<PageDown>` |  |
| `<C-b>` | `scroll_preview` | window | moved | `<PageUp>` |  |
| `l` | `focus_preview` | window | missing | - | `l` opens the folder or file; task `filetree.nvim/native-tree-keys-missing-from-the-neo-tree-audit-invert` |
| `S` | `open_split` | window | moved | `sv` |  |
| `s` | `open_vsplit` | window | moved | `sg` |  |
| `t` | `open_tabnew` | window | moved | `st` |  |
| `w` | `open_with_window_picker` | window | moved | `sw` |  |
| `C` | `close_node` | window | same | `C` |  |
| `z` | `close_all_nodes` | window | same | `z` |  |
| `R` | `refresh` | window | same | `R` |  |
| `a` | `add` | window | same | `a` |  |
| `A` | `add_directory` | window | moved | `a` | a name ending in `/` makes a folder; `A` is create-from-template |
| `d` | `delete` | window | same | `d` | moves to the trash (`trash.mode = "permanent"` deletes) |
| `T` | `trash` | window | moved | `d` |  |
| `u` | `undo` | window | moved | `U` | undo the last trash |
| `U` | `restore_from_trash` | window | moved | `<leader>th` | the trash history |
| `r` | `rename` | window | same | `r` |  |
| `y` | `copy_to_clipboard` | window | moved | `c` | `c` stages a copy, `p` pastes |
| `x` | `cut_to_clipboard` | window | same | `x` |  |
| `p` | `paste_from_clipboard` | window | same | `p` |  |
| `<C-r>` | `clear_clipboard` | window | moved | `X` |  |
| `c` | `copy` | window | moved | `c` | stage the copy, paste it on the target folder |
| `m` | `move` | window | moved | `M` |  |
| `e` | `toggle_auto_expand_width` | window | moved | `e` | cycles three widths |
| `q` | `close_window` | window | same | `q` |  |
| `?` | `show_help` | window | same | `?` |  |
| `<` | `prev_source` | window | moved | `!` |  |
| `>` | `next_source` | window | moved | `"` |  |
| `H` | `toggle_hidden` | filesystem | same | `H` |  |
| `/` | `fuzzy_finder` | filesystem | same | `/` |  |
| `D` | `fuzzy_finder_directory` | filesystem | missing | - | task `filetree.nvim/native-tree-keys-missing-from-the-neo-tree-audit-invert` |
| `#` | `fuzzy_sorter` | filesystem | n/a | - | the filter ranks its matches itself |
| `f` | `filter_on_submit` | filesystem | moved | `/` | `f` finds files from the node |
| `<C-x>` | `clear_filter` | filesystem | moved | `<C-C>` |  |
| `<bs>` | `navigate_up` | filesystem | moved | `-` | `<BS>` goes back in the root history |
| `.` | `set_root` | filesystem | moved | `gp` | locks the cwd on the folder |
| `[g` | `prev_git_modified` | filesystem | missing | - | task `filetree.nvim/native-tree-keys-missing-from-the-neo-tree-audit-invert` |
| `]g` | `next_git_modified` | filesystem | missing | - | task `filetree.nvim/native-tree-keys-missing-from-the-neo-tree-audit-invert` |
| `i` | `show_file_details` | filesystem | moved | `I` |  |
| `b` | `rename_basename` | filesystem | moved | `r` | `r` renames; the stem is selected |
| `o` | `show_help (order by)` | filesystem | moved | `<leader>so` |  |
| `oc` | `order_by_created` | filesystem | moved | `<leader>so` | `<leader>so` steps through the criteria |
| `od` | `order_by_diagnostics` | filesystem | missing | - | task `filetree.nvim/native-tree-keys-missing-from-the-neo-tree-audit-invert` |
| `og` | `order_by_git_status` | filesystem | missing | - | task `filetree.nvim/native-tree-keys-missing-from-the-neo-tree-audit-invert` |
| `om` | `order_by_modified` | filesystem | moved | `<leader>so` |  |
| `on` | `order_by_name` | filesystem | moved | `<leader>so` |  |
| `os` | `order_by_size` | filesystem | moved | `<leader>so` |  |
| `ot` | `order_by_type` | filesystem | moved | `<leader>so` |  |
| `d` | `buffer_delete` | buffers | moved | `dd` | action of the buffers view, not bound in the files view; not bound on the files tree buffer |
| `bd` | `buffer_delete` | buffers | moved | `dd` | not bound on the files tree buffer |
| `<down>` | `move_cursor_down` | fuzzy | n/a | - | the filter has no list window to move in |
| `<up>` | `move_cursor_up` | fuzzy | n/a | - | see <down> |
| `<S-CR>` | `close_keep_filter` | fuzzy | n/a | - | the prompt keeps the filter on <CR> |
| `<C-CR>` | `close_clear_filter` | fuzzy | n/a | - | `<C-C>` clears it |

## Keys only the own tree binds

No neo-tree counterpart (mostly feature keys, see [BINDINGS/KEYMAPS.md](BINDINGS/KEYMAPS.md)): `+`, `<2-RightMouse>`, `<3-RightMouse>`, `<4-RightMouse>`, `<RightMouse>`, `<C-CR>`, `<C-N>`, `<C-P>`, `<C-S>`, `<LeftMouse>`, `<M-C-CR>`, `<M-s>`, `<S-CR>`, `B`, `E`, `L`, `O`, `W`, `g<BS>`, `gM`, `gP`, `gb`, `gm`, `go`, `gr`, `gs`, `gy`, `gz`, `[F`, `[M`, `[R`, `[a`, `[e`, `[f`, `[m`, `[s`, `]F`, `]M`, `]R`, `]a`, `]b`, `]f`, `]m`, `]s`, `<leader>.`, `<leader>fm`, `<leader>ms`, `<leader>rb`, `<leader>sO`, `<leader>sm`, `<leader>sp`, `D`, `i`, `MI`, `ML`, `MM`, `MR`, `rq`, `tf`, `tg`, `w`, `f`, `l`, `h`, `A`, `P`, `<BS>`.

