# TESTS/

Everything CI runs, plus the manual pass it cannot.

| | |
| --- | --- |
| [`smoke.lua`](smoke.lua) | integration: every feature module loads, opt-out defaults resolve, registry resolver + binding catalog work, every `:Filetree` route and positional argument has a text for the option float; repo hygiene: no code, test or doc file points into the author's private notes vault |
| [`units.lua`](units.lua) | unit: util layer, neo-tree adapter helpers, the reference engine's apply/undo layer and the chooser, and `context_menu`'s click handling (headless, so CI-gated): only a text row of the tree window opens the menu — not the row right below the last line, far below it, the statusline/separator/winbar (`line == 0`), the tabline (`winid == 0`) or another window; a wrapped last line counts on every one of its rows; a tree scrolled sideways (where `screenpos()` of the last line is off screen) still guards correctly |
| [`menu.lua`](menu.lua) | unit: `integrations/menu.lua`, against a stubbed `filetree` module |
| [`cwd_mode.lua`](cwd_mode.lua) | unit: the cwd/root policy feature, against a stub adapter and a temp tree |
| [`sidebar_guard.lua`](sidebar_guard.lua) | unit: `&winfixbuf` pinning of the tree window, neo-tree event (un)subscription, no-op on a non-neotree adapter |
| [`kit_slot.lua`](kit_slot.lua) | unit: `ui/kit_slot` registers the tree at `lib.nvim.ui.kit.sidebar.register_foreign` (stub adapter, real kit): a kit sidebar and the tree share one slot both ways, a floating tree takes none, the name option, teardown |
| [`nav_switch_toggle.lua`](nav_switch_toggle.lua) | unit: `source_switcher` (pick / cycle / display names for neo-tree sources, and the optional `tests` source being found by the module neo-tree-tests-source.nvim really ships, without loading neotest) and `tree_toggle` (global positional toggle keys), plus the neo-tree adapter's E95 self-heal in `toggle_at` and the bookkeeping of its `renderer.redraw` hook install (a failed wrap is never marked as installed; a reload re-points instead of stacking), `on_render`'s late install for a lazily-loaded neo-tree (armed after the retries, deleted on unsubscribe) and the `package.preload` hoist not poisoning a neo-tree that arrives later — against a stubbed `neo-tree` / `neo-tree.command` / `neo-tree.ui.renderer` |
| [`config_schema.lua`](config_schema.lua) | unit: the per-feature option schemas (`filetree.config.schema`) — the engine, the `setup()` paths (typo, wrong type, out-of-range, non-table body, the deprecated `refs` options), and a drift check that every feature module exports a `SCHEMA` accepting its own defaults and declaring every option it reads |
| [`create_from_template.lua`](create_from_template.lua) | unit: `create_from_template`'s template-first flow — `M.move` never crossing the `[custom]`/`[builtin]` boundary, header rows only for mixed sets, filename pre-filled from the picked template, and the reorderable picker's cursor kept off header rows (against a `ui.kit` picker double that owns a real results window); on the pickers.nvim path the four shipped `*.lua.tpl` templates are previewed as Lua (not smarty), while other `.tpl` files and user templates keep their filetype (against a `pickers.engines` stand-in) |
| [`cheatsheet.lua`](cheatsheet.lua) | unit: the paged `?` cheatsheet, the `integrations.pickers` opt-out (filetree keys / other buffer keys / commands, `<Tab>` paging and wrap-around, `<leader>` display) and the pickers.nvim bridge (`util/pickers`, soft dependency) against stand-in `pickers.*` modules |
| [`keys.lua`](keys.lua) | unit: keys claimed twice (`util/key_conflicts`) — the shipped defaults claim none with every keymap feature on; a forced clash is found, the live owner identified (incl. Ctrl keys, whose `lhsraw` Vim tags), recommended alternatives are free (prefix-safe, family-first), moving a claim rebinds open and later trees and yields the `setup()` fragment; the cheatsheet's conflicts page and its `<CR>` flow |
| [`open_literal_spec.lua`](open_literal_spec.lua) | unit: every place that opens a file takes its name literally (`find_files`, `open_variants`, `open_replace`, `preview`, `smart_create`, `create_from_template`, `diff`, the report of `refs`, the native tree, the adapters), with `lib.nvim.buffer.open_literal` and with the fallback for a lib.nvim without it; the same for `buffer_save` under a typed name, the folder change of `tree_traverse` and the listing of netrw |
| [`named_pipe_spec.lua`](named_pipe_spec.lua) | unit: a named pipe is neither opened (`open_variants`, `open_replace`, the own tree) nor read for the preview, and it is said: either would hold Neovim until something writes to it |
| [`file_clipboard.lua`](file_clipboard.lua) | unit: `features/system/file_clipboard` — what each platform's clipboard tool is handed (exact argv / stdin / environment) for awkward names (space, `&`, `'`, `$`, `[ ]`, umlauts, POSIX backslashes), `backend.run` (spawner arguments, exit code / signal / timeout / spawn failure, first-stderr-line, the absolute PowerShell path; once against a stubbed `vim.system`, once really spawning this nvim as a stand-in tool), the target choice (marks else the cursor node, marks left alone, stale paths skipped) and the messages with their levels, against a stubbed backend; plus an opt-in real Windows round trip (`FILETREE_TEST_REAL_CLIPBOARD=1`, overwrites the clipboard). The key and `:Filetree clipfiles` wiring is pinned in `keys.lua` |
| [`compress_spec.lua`](compress_spec.lua) | unit: `features/system/compress` — the argv `zip` and a bsdtar are handed (`zip` only from one folder, one `-C` per source for bsdtar, a name starting with `-` passed as `./name`), the naming (`<name>.zip` beside the source, `_2`/`_3` instead of overwriting, the answer to the `together` prompt, no zip inside a folder it compresses), the target choice (marks else the cursor node, stale marks dropped) against a stub adapter and marks; plus a real round trip with whichever tool the machine has (skipped without one): a folder with its contents and two marked files, sources left alone |
| [`term_run_spec.lua`](term_run_spec.lua) | unit: `features/system/term_run` — which files run (`.ps1`, `.sh`, a `runners` entry) and which only have their path typed, the line per shell family (a `.ps1` as itself in PowerShell, with `& '...'` for a path with a space, through `-File` from bash), the argv handed to a terminal.nvim stand-in (`run`, or `send` without Enter), the command-line fallback (`:!` with `%` escaped, never run), `backend = "terminal"` without terminal.nvim refused, and `open_with`'s `<leader>sm` sending a script there |
| [`who_locks.lua`](who_locks.lua) | unit: `features/infra/who_locks` — the `--json` report against a stubbed neo-tree `fs_watch` upvalue and a `lib.nvim.cross.fs.lock` double (watchers ok / unreachable / not loaded) |
| [`env_roots.lua`](env_roots.lua) | unit: the named-root layer (`util/env_roots`, top-level `env_roots` option) — `fold` (env var / `$NVIM_CONFIG_DIR` without a variable / user-defined roots, longest match, `enable = false`, `force`), `expand`, `remap` (a path recorded on another machine re-anchored under this one's roots), the config validation, and where it is applied: `path_copy`'s absolute formats and the absolute file lists staying real while `env_rooted` folds, the inserted Markdown link, a created symlink (relative inside one root, also when another plugin registered a root inside it, absolute across two, `relative = "never"/"always"`), and the refs engine's `$VAR` / `${VAR}` / `%VAR%` link targets (resolved, and refolded in the spelling they were written in) |
| [`file_id_spec.lua`](file_id_spec.lua) | unit: equal file numbers above 2^53 are no proof of one file |
| [`device_walk_spec.lua`](device_walk_spec.lua) | unit: `features/fileops/trash/device_walk`, the check for another device below a folder, split over threads for a large tree: a mounted volume, an unreadable folder and a listing that breaks off refuse, and so do a thread that fails, says nothing, says something else or does not start; a small tree starts no thread; on Windows a plain folder is not looked at one by one. Devices and failures are stand-ins |
| [`dir_reader_spec.lua`](dir_reader_spec.lua) | unit: `util/dir_reader`, the pipe the loop polls (Linux, macOS) and the shared memory a timer looks at (Windows, run on every system): each lists what `uv.fs_scandir` lists (names with spaces, umlauts, a line break; missing and unreadable folders), more requests than threads, a request from a callback; the Windows way leaves no pipe and no active handle, takes a long answer in pieces, throws away the answer of an old request, survives a reload and says so without memory |
| [`dir_reader_pieces_spec.lua`](dir_reader_pieces_spec.lua) | unit: the answer for a large folder comes through the shared memory of the Windows way in one piece |
| [`marks_auto_clear.lua`](marks_auto_clear.lua) | unit: `features/org/marks`' idle timeout `marks.auto_clear_ms` — `touch()` on every mark-facing keymap handler and not on the read-only `is_marked`/`get_marked`/`count` checks (against a recording `lib.nvim.debounce` double), what the fired callback does (clear + one notify, silent on an empty set), `clear_all`/`teardown`/re-`setup()` cancelling the pending handle, `auto_clear_ms = 0` building none; once end to end with the real timer (idle clear and its checkmarks, re-arm restarts the full delay, `clear_all`/`teardown`/re-`setup()` leave no armed timer behind — counted via `uv.walk`). Also pins `mark_visual(true)` really unmarking |
| [`marks_order.lua`](marks_order.lua) | unit: `features/org/marks`' output order `marks.order` — default `"marked"` (three marks in scrambled order come back as set, unmark + re-mark moves to the end, bulk marks (mark all visible and a Visual selection) number only new nodes in tree order behind existing ones, folders and files mixed), `"tree"` (sorted by full path), schema rejects other values, `DEFAULTS` carries the default; end to end through `path_copy` (clipboard lines in mark order) |
| [`marks_bulk_cap_spec.lua`](marks_bulk_cap_spec.lua) | unit: mark all, unmark all and invert say so when they stopped at `max_visible_nodes` |
| [`sibling_nav.lua`](sibling_nav.lua) | unit: `features/nav/tree_traverse`' sibling jumps (`]s`/`[s`) on a stub adapter — nested tree: the jump skips the children of an expanded sibling, stops at the parent's first/last child and never climbs out of the cursor's folder; count moves N siblings (clamped); `sibling_wrap = true` wraps inside the parent; a flat depth-1 listing (mini.files, netrw, oil) degrades to plain next/previous; schema declares the new options |
| [`traverse_up_cursor_spec.lua`](traverse_up_cursor_spec.lua) | integration, own tree: `-` of `tree_traverse` leaves the cursor on the folder one comes from, also with a count |
| [`quickpick.lua`](quickpick.lua) | unit: `features/nav/quickpick`, the numbered quick-pick mode -- the pure numbering and input parser (content filter, viewport range, ordering by rendered line, the 10^width cap, the tree's root never numbered, the prefix/digit/backspace state machine, indicator text and geometry); the order `get_visible_nodes` hands over per adapter (the real mini.files, oil and netrw adapters against stand-ins, neo-tree and nvim-tree as shaped doubles); and the lifecycle against a fake tree adapter that owns a real buffer and window, driven with `nvim_feedkeys` through the real buffer-local keys: start/open/prefixes, folder toggling and renumbering, content cycling, Esc, the idle timeout and its restart, silencing, exact restore of the tree's own mapping on a key the mode took over, focus loss / window close / buffer wipe, scroll and resize, boot of a closed tree (count, cwd, a tree that never opens), no leaked timer/autocmd/extmark/float, plus `setup()` wiring (global keys with a count, `:Filetree quickpick`, config validation) |
| [`quickpick_neotree.lua`](quickpick_neotree.lua) | integration: the same mode against a **real neo-tree**, in its own process -- boot of a closed tree, labels on the lines of the nodes they name, the tree's root line unlabelled, a never-opened folder really loading and renumbering, a `v`-prefixed open landing in a new split beside the editor, neo-tree's own buffer-local keys identical afterwards. Prints an `n/a` line without neo-tree |
| [`gaps.lua`](gaps.lua) | unit: fs-heavy and lifecycle modules `units.lua`/`smoke.lua` had not reached yet — see "gaps.lua" below |
| [`adapter_lines.lua`](adapter_lines.lua) | integration: the adapter's line→node mapping, against a **real neo-tree and a real nvim-tree** (nvim-tree when installed) — plus three neo-tree-only regression pins: a background-tab redraw resolving the tree's own per-tab state (not whichever tab is current), two simultaneously live per-tab trees each resolving and decorating their own tree without bleeding into the other's, the right-click menu (`context_menu`, real kit menu) acting on the clicked node rather than the line neo-tree had remembered before the click and ignoring clicks below the last node / on line 0 / in another window, and the `is_expanded` tri-state of the node contract (`true`/`false` for a directory, `nil` for a file) on both backends |
| [`group_empty_dirs_collapse.lua`](group_empty_dirs_collapse.lua) | integration: `<S-CR>` (`open_variants.open_badd_or_collapse`) collapsing a neo-tree `group_empty_dirs` merged directory line, against a **real neo-tree** — drives the actual `<CR>`/`<S-CR>` buffer keymaps, not the adapter function directly |
| [`neotree_redraw_hook.lua`](neotree_redraw_hook.lua) | integration: the `renderer.redraw` monkeypatch (`adapter/neotree.lua`'s `install_redraw_hook`/`hoist_redraw_hook`) against a **real neo-tree**, run in its own process — real `copy_to_clipboard`/`cut_to_clipboard` (`y`/`x`) in the exact load order a lazily-loaded neo-tree.nvim gives, and the last-resort tab probe's ghost-state cleanup |
| [`neotree_collapse_redraw_coalesce.lua`](neotree_collapse_redraw_coalesce.lua) | integration: `adapter/neotree.lua`'s `M.redraw_soon()` coalescing helper against a **real neo-tree** — a burst of `redraw_soon()` calls settles into exactly one real `renderer.redraw`, `M.redraw()`/`collapse_node` stay synchronous and immediate. Investigated as part of the "modified" icon blinking on folder collapse; `opened_sync` (the original motivating caller) turned out not to need it and now calls `redraw()` directly, so no production call site uses `redraw_soon` today |
| [`collapse_all_backends.lua`](collapse_all_backends.lua) | integration: `adapter.collapse_all` and `tree_toggle.collapse_on_toggle` against a **real neo-tree** (and nvim-tree when installed) — folders opened by hand (neo-tree's own `toggle_directory`) close on the next open, only the current file's chain stays; also after a close by `nvim_win_close`; a file outside the root keeps nothing; `collapse_all()` lands on the top-level entry; with the option off the folders stay open as before; a `group_empty_dirs` line is back to its first folder; on nvim-tree the kept chain and the cursor on the top-level entry. Read back through neo-tree's own `renderer.get_expanded_nodes`. The stub-based counterpart (which tab, a chain through a junction, another spelling of the root, the merged-line refresh) is in `units.lua` |
| [`sort_cycle_backends.lua`](sort_cycle_backends.lua) | integration: `adapter.set_sort` / `get_sort` and `features.nav.sort_cycle` against a **real neo-tree** -- the order the real tree renders and where the cursor lands afterwards; the stub-based counterpart is `sort_cycle_spec.lua` |
| [`sheets_spec.lua`](sheets_spec.lua) + [`sheets/`](sheets/) | test sheets (testing.nvim `testing.sheet`): the automated half of a live check, each sheet one case `sheet:<id>`, run by the RPC klicker in a child editor and compared with screen snapshots under `__snapshots__/sheets/`. `diag-badges-neotree.sheet.lua` puts a **real neo-tree** (child editor from [`minimal_init_sheet_neotree.lua`](minimal_init_sheet_neotree.lua)) under `lsp_diagnostics`: badges on the file nodes and the folders, still there after neo-tree's own redraw and a focus change, gone with the diagnostics. Gated on CI, which checks out neo-tree, nui and plenary at pinned commits for it — see "Test sheets" below |
| [`binding_sheets_spec.lua`](binding_sheets_spec.lua) | unit: every key and every command of the own tree has a test sheet that presses it, or stands in the spec's `LEFT_OUT` with the reason -- read from what is bound with every feature on, so a new key without a sheet is red |
| [`binding_surface.lua`](binding_surface.lua) | not a spec: collects those keys and commands and finds the sheets that press them; run directly it prints the table |
| [`minimal_init_sheet_files.lua`](minimal_init_sheet_files.lua) | not a spec: the child editor of the sheets that press keys -- `minimal_init.lua` and `_G.B`, which prepares a project and looks at the disk and the screen; clipboard, trash and the opening of programs are stand-ins |
| [`native_contract_spec.lua`](native_contract_spec.lua) | unit: the contract of the own tree, without a window -- `filetree.registry` and `require("filetree").source` / `.decorator` / `.action` writing into lib.nvim's lists, the `sources` / `decorators` / `actions` options of `setup()` (a later `setup()` replaces only what `setup()` brought), the example source of `docs/api.md` (compiles, runs, under 40 lines); the pure line renderer (`native/render/line`: indent, expander, icon, a merged `a/b/c` line with one span per folder, byte columns with multibyte names), the width share-out (`native/render/columns`: columns go before badges, lower priority first, the name last; `truncate` by display width) and the badge store (`native/decor/store`: folders add up what lies below them, `replace` reports only what differs, 10k paths with one change under 0.5 ms) |
| [`native_view_spec.lua`](native_view_spec.lua) | integration: the own tree (backend `native`) against a real temp directory, through the adapter contract -- window and options (`winfixbuf`, `foldmethod=manual`), lines and nodes (the root line is no node, `is_expanded` tri-state, an empty folder stays a folder), folding with the cursor staying on its node, a merged `a/b/c` line resolving every folder inside it, `open_reveal` (no focus, root rules), a refresh that keeps open folders and removes a vanished one, `get_expanded_paths` / `expand_paths`, `collapse_all` with a path to keep, sort, hidden names, line marks, opening files outside the tree window, the four positions, the only window of a tab, two tabs sharing one read; a folder cut at `max_entries` with a line for the rest that is no node; timed: 10 000 entries (expand, reopen, decorating a screen of lines), opening the tree again and opening a new one |
| [`native_backend_spec.lua`](native_backend_spec.lua) | integration: what the suites against a real neo-tree pin, against the own tree -- `collapse_on_toggle` (only the current file's chain stays open, also after a close by `nvim_win_close`, a file outside the root or a scratch buffer keeps nothing, off: folders stay), the cursor staying on its entry through a re-sort, the numbered quick-pick mode in a real tree window (boot of a closed tree, labels on the lines of their nodes, a folder renumbering, a `v`-prefixed open in a split, the tree's own keys identical afterwards), `<S-CR>` on a folder and on a merged `a/b/c` line, two trees live in two tabs each resolving its own |
| [`native_decor_spec.lua`](native_decor_spec.lua) | integration: decorators on the own tree -- a registered decorator's badge on the row of its path, a folder (also one never opened) showing the worst status or the count below it, keys that change and a full reload through `all()`, two changes in one tick asking for one redraw, a decorator registered late and one removed, the slots `name` / `line` / `column`, what gives way in a narrow window, `key = "id"`, and a decorator that raises being switched off and named once |
| [`native_watch_spec.lua`](native_watch_spec.lua) | integration: the own tree follows the disk -- a file created, deleted or added to an open folder outside the editor shows without a refresh, a change in a folder that was never opened reads nothing, sixty files in a row cost a few reads at most, the cursor stays on its node, a merged `a/b` line splits when the outer folder gains an entry, a deleted open folder goes with its rows; the handles: counted, shared by two views of one root, closed with the window, `release` / resume for an operation, a tree opened again catching up; a folder with an event storm reported once after it went quiet; `native.watch = false` |
| [`native_search_spec.lua`](native_search_spec.lua) | integration: search on the own tree -- the three listing tiers (`fd`, `rg --files`, Lua walk) list the same files and a cancelled one calls nothing more; hits from folders the tree never opened, laid over the tree; smart case and several words; clearing shows the tree line for line with its cursor and open folders, also when cleared at once (20 of 20) and with no late answer drawing over it; a replaced search shows only the last one's hits; a change on disk stays out of the hits and is in the tree after clearing; `search_max`; `set_root` ends a search; `filter.apply` / `filter.clear` drive it |
| [`native_action_spec.lua`](native_action_spec.lua) | the action table of the own tree (E4) -- pure: a source's action ranks first, then priority, then feature before plugin before the tree's own, the one-line reason when nothing applies, `skip` for an action running on its own key; in a real tree: another plugin's action with `needs` (runs on a file, says why on a folder), the marked nodes as the selection (checked as a whole), a feature key taken into the table (`I`: the plugin's action on markdown, the feature's on lua), a key `adapter_keymaps` switched off stays `<Nop>` after a re-read and is not offered, `-` (up) and `sw` (window picker, stubbed), trees at the top and bottom, the operation pipeline (`FiletreeChanged` reads one folder for a create, two for a move, with `watch = false`), the `?` page "here", the context menu, `:Filetree action`, `:edit <folder>` shows the tree in that window |
| [`native_perf_spec.lua`](native_perf_spec.lua) | performance: the change budgets of the concept -- a status change of one node with 10 000 lines in the tree (median of 41 under 1 ms, not one buffer write); five new files a second in a folder of 2000 entries for 6 s (`FILETREE_PERF_LONG=1`: 20 s) keep one read of it at a time, not more reads than changes, the last file shown, no answer (merge, write) over 50 ms (the gap in the loop is only printed); the work on an answer is measured in processor time, so a busy machine does not read as a slow tree; budgets five times as wide with `CI` set |
| [`native_features_spec.lua`](native_features_spec.lua) | integration: a full `setup({ adapter = "native" })` and the features on the own tree, each through its own key or API -- `tree_toggle` (`<M-l>`, reveal), the feature keys bound on the tree buffer, `<CR>` through the preview feature, `close_on_open`, `auto_reveal`, `marks` (drawn, and drawn again after a refresh), `lsp_diagnostics` on the file line and its folders, `collapse_all` (`W`), `sort_cycle`, `tree_traverse` (`+` / `-`), `buffer_cycle`, `adapter_keymaps`, the health check; no message at warning level in the whole run |
| [`linked_buffer_badges_spec.lua`](linked_buffer_badges_spec.lua) | integration: the marks of an open file (`opened_sync`, `lsp_diagnostics`) are on its node when the tree and the buffer name its folder differently, one through a link, the other by its real name |
| [`moved_buffers_spec.lua`](moved_buffers_spec.lua) | integration: which open buffers go along with a rename or move by `smart_rename`, `rename_batch`, `move` and `copy_move`: opened through a link, two of one file, a buffer that is no file; with a lib.nvim that is too old the file stays and the reason is said |
| [`native_drive.lua`](native_drive.lua) | not a spec: the bench of the `native_drive_*_spec.lua` files -- a project on disk, a full `setup({ adapter = "native" })`, the tree open, and the places a feature asks something (`vim.ui.input`, `ui.kit.input`, `filetree.util.select`, `filetree.util.confirm`, `filetree.util.confirm_choice`) answered from a queue that records what was asked; a prompt nobody queued an answer for is dismissed and counted |
| [`native_drive_wait_spec.lua`](native_drive_wait_spec.lua) | the waits of that bench while the editor is held up for longer than they last: what is due by then still counts, and what never happens still ends the wait with a no |
| [`native_drive_paths_spec.lua`](native_drive_paths_spec.lua) | integration, own tree: `path_copy` (every key, marks win over the cursor), `copy_file_list` (files and folders, absolute and relative, the list saved to a file), `lua_require_copy`, `markdown_links` (copy, recursive, from marks, insert into the editor window) |
| [`native_drive_fileops_spec.lua`](native_drive_fileops_spec.lua) | integration, own tree, watcher off (only the announcement of an operation can bring the tree up to date): `smart_create`, `smart_rename` (the buffer follows, a taken name asks), `move` (into a folder, into one it creates, with marks), `trash` (No and Yes, one question for marks; the OS trash is a folder), `rename_batch`, `create_from_template`, `link_create` (mark and paste, the prompt), `open_replace` (replace and swap), `buffer_save`; counts the refreshes of the whole tree the features ask for (0) |
| [`native_drive_search_system_spec.lua`](native_drive_search_system_spec.lua) | integration, own tree: `find_files` and `grep_in_dir` (the folder handed to pickers.nvim, the picked file revealed), `live_search`, `spotlight_node`, `open_in_fm`, `open_with` (system default, an app key, the list), `shell_run` (the folder of the node, a split of its own), `file_clipboard`, `pdf_open`, `pdf_create`, `compress` (the real archiver), `mdview_open`; what leaves the editor is a stand-in that records what it was asked |
| [`native_drive_ui_spec.lua`](native_drive_ui_spec.lua) | integration, own tree: `window_style`, `cursor_hide`, `breadcrumbs` (the editor window's winbar, the tree's own bar untouched), `link_marker`, `node_info`, `cheatsheet` (the page "here", actions without a key by name), `context_menu` (a right click opens it on the clicked node, an entry picked by key and by click, no menu below the last line), `kit_slot`; a float opened from the tree does not move the tree's cursor (`auto_reveal`) |
| [`native_drive_nav_spec.lua`](native_drive_nav_spec.lua) | integration, own tree: `project_root`, `cwd_sync` (cwd and root follow the project of the file), `cwd_mode` (cycle, lock on a folder), `reveal_alt` (the alternate of the editor window), `diff`, `hooks_api` and `safety` around a delete (a backup of one file), `:Filetree wholocks`, `no_name_guard`, `layout_guard` (the tree keeps its side and its width) |
| [`native_drive_views_spec.lua`](native_drive_views_spec.lua) | integration, own tree, a view that is not the files (buffers): twenty feature keys on the head of a section say that there is nothing to act on, ask nothing and change nothing; on a buffer node the path features, a rename and a delete act on its file and the view follows; `filter` and the sort say that they act on the files; a create names the folder it takes; a registered source is asked again after a file operation |
| [`native_drive_rest_spec.lua`](native_drive_rest_spec.lua) | integration, own tree: `preview` (`<Tab>` shows the node in the editor window, follows the cursor, ends where it began), `open_variants` (`sg`, `sv`, `st`, `gb`), `window_size_cycler` (`w`, with a count), `tree_reset` (`<Esc>` clears the filter), the bulk and jump keys of `marks`, `]s` / `[s`, `broken_link_notify` |
| [`native_explorer_spec.lua`](native_explorer_spec.lua) | integration, own tree as an explorer of `lib.nvim.explorer`: who owns the tree buffer, the path under the cursor (files and buffers view, a row without a path), `reload_all()`, and `User FileopsChanged` of fileops.nvim (one folder read, the reload after it skipped; a move read by the reload) |
| [`native_crossplugin_spec.lua`](native_crossplugin_spec.lua) | integration, own tree: the calls other plugins make, made their way: `adapter().open_reveal(path)` (gopath, ui.kit, images), `open_reveal(file, 0)`, a root provider and a name suggestion (casedesk), `:Filetree open <dir>` as a command table (tasks), with the tree open and closed, the filetype and the context-menu entries (ui), `filetree.refs` (fileops, gitsuite) |
| [`fake_tree.lua`](fake_tree.lua) | not a spec: what the small feature specs share -- runtimepath, scratch folder, a stand-in adapter whose cursor the spec sets, the checks |
| [`own_dirs.lua`](own_dirs.lua) | not a spec: points Neovim's data, state, cache and config folders at throwaway ones, so that a script started directly never writes your sessions or backups |
| [`own_dirs_spec.lua`](own_dirs_spec.lua) | unit: every script that loads the plugin loads `own_dirs.lua` first; two of them, started directly, write nothing into the folders of the person |
| [`refs_project.lua`](refs_project.lua) | not a spec: what the specs of moved code share -- a small project, a move with its references |
| [`move_source_stays_spec.lua`](move_source_stays_spec.lua) | unit: a move to another file system that cannot remove the source is reported, not counted as a move (Linux) |
| [`paste_overwrite_spec.lua`](paste_overwrite_spec.lua) | unit: "Overwrite" never costs a file that nothing takes the place of: pasting into the own folder, links, two items of one name, a failed copy, and a target with something mounted in it (Linux) |
| [`copy_tree_spec.lua`](copy_tree_spec.lua) | unit: copying a folder (`util/copy_tree`): into itself, where it may not, one that may not be read, the rights of a folder, a named pipe |
| [`rename_batch_spec.lua`](rename_batch_spec.lua) | unit: the batch rename: what is typed into its buffer is what happens on disk |
| [`refs_moved_file_spec.lua`](refs_moved_file_spec.lua) | unit: a reference in a file that is moved in the same step as its target |
| [`refs_own_imports_spec.lua`](refs_own_imports_spec.lua) | unit: the relative imports of a moved script or folder keep their targets |
| [`refs_delete_code_spec.lua`](refs_delete_code_spec.lua) | unit: a delete names the code files that still refer to the file and leaves them alone |
| [`refs_files_spec.lua`](refs_files_spec.lua) | unit: which files and buffers a rename rewrites (unsaved, locked, linked, `node_modules`), and that every other byte stays |
| [`refs_module_names_spec.lua`](refs_module_names_spec.lua) | unit: which `require()` and import a rename rewrites, and to what: Lua modules, scripts, renamed folders |
| [`refs_c_go_spec.lua`](refs_c_go_spec.lua) | unit: `#include` lines of C and C++ and the import paths of Go after a move |
| [`refs_moved_outside_spec.lua`](refs_moved_outside_spec.lua) | unit: `:Filetree refs moved` after a move in a shell, and the files `refs.scan.ignore` keeps as they are |
| [`refs_python_spec.lua`](refs_python_spec.lua) | unit: Python imports follow a renamed or moved module, and a moved file keeps its own |
| [`refs_apply_bytes_spec.lua`](refs_apply_bytes_spec.lua) | unit: rewriting a reference changes the reference and no other byte (CRLF, BOM, last line) |
| [`search_slow_root_spec.lua`](search_slow_root_spec.lua) | unit: find files, find directory, grep without a node and `:Filetree references` wait for the project root of a slow folder instead of searching the stand-in; in a fast folder nothing waits; search backends are stand-ins |
| [`refs_slow_root_spec.lua`](refs_slow_root_spec.lua) | unit: `d`, the cascade of linked assets and `refs unused` wait for the project root of a slow folder and delete nothing while it is unknown; the slowness is a gate in front of `uv.fs_scandir`, trash programs are stand-ins |
| [`refs_assets_safety_spec.lua`](refs_assets_safety_spec.lua) | unit: the cascade delete of linked assets keeps every one it cannot prove to be an orphan (named elsewhere, search cut short or blind, unreadable file or folder, link leading out of the assets folder, asset changed after the check); trash programs are stand-ins |
| [`trash_asset_picker_spec.lua`](trash_asset_picker_spec.lua) | unit: "Inspect first" lists the assets of a document and only the ticked ones go with it, under real keys in a child editor: kept rows, the way back, keys typed ahead, `delete` typed for a permanent delete that takes assets along (from every dialog), double clicks beside the list, leaving and resizing it, exactly one answer, the count of rows not seen yet, what the yes/no says of kept assets, long names and long lists; the trash is a folder of the spec |
| [`smart_rename_lsp_spec.lua`](smart_rename_lsp_spec.lua) | unit: the edits language servers send for a rename (stand-in clients): offset encoding, several servers, a silent one, an edit without a version, and one that fails or is applied by half (the question, what the message names, no UI) |
| [`late_questions_spec.lua`](late_questions_spec.lua) | unit: questions that delete or overwrite and come when some work is done (`move`, the repair of a link, `d` after a slow scan, a `U` that had to wait) do not take a key meant for the tree; the question for several says that "Delete all at once" checks no references, and `confirm = false` checks none either |
| [`late_window_spec.lua`](late_window_spec.lua) | unit: an answer after another window was entered: the terminal of `shell_run` and the file of `:Filetree references` go to the window they were asked in, without the focus or a buffer of another one; the terminal stays in the asking tab page and does not run when that one is closed; no list opens under who has moved on or is typing |
| [`exact_buffer_spec.lua`](exact_buffer_spec.lua) | unit: "the buffer of this file" is that one, not one whose name contains it |
| [`link_repair_keeps_link_spec.lua`](link_repair_keeps_link_spec.lua) | unit: a link repair that cannot create the new symlink keeps the old link (junctions, the creating of symlinks is a stand-in) |
| [`compress_taken_name_spec.lua`](compress_taken_name_spec.lua) | unit: a zip does not take the place of one that another run is still writing or that appeared since the names were picked (no archiver is started) |
| [`rename_batch_dry_run_spec.lua`](rename_batch_dry_run_spec.lua) | unit: a dry run of the batch rename keeps its buffer with the typed names |
| [`smart_create_existing_folder_spec.lua`](smart_create_existing_folder_spec.lua) | unit: creating a folder that exists says so instead of "Created" |
| [`smart_create_refused_spec.lua`](smart_create_refused_spec.lua) | unit: where nothing can be created (`a`, the folder `M` makes) the reason is said and nothing raises; `~/` is the home folder |
| [`buffer_save_update_spec.lua`](buffer_save_update_spec.lua) | unit: with `force = false`, "Saved" is said only when something was written |
| [`safety_backup_spec.lua`](safety_backup_spec.lua) | unit: the backups before a destructive operation: two of one name in one second, `max_backups` per file, the line of `:checkhealth` |
| [`refs_unused_blind_spec.lua`](refs_unused_blind_spec.lua) | unit: a referrer that cannot be read and a provider that fails to plan leave a reference search incomplete: `refs unused`, the check before the trash and the assets of a deleted document offer nothing and name the file or provider |
| [`refs_delete_scope_spec.lua`](refs_delete_scope_spec.lua) | unit: what offers a file for deletion (`refs unused`, the check before the trash, the assets of a deleted document) searches the widest project around it; a listing of references keeps the nearest one; the home folder is no project |
| [`refs_unused_hidden_refs_spec.lua`](refs_unused_hidden_refs_spec.lua) | unit: `refs unused` and the check before the trash see a link in a UTF-16 file, a hidden folder, an unsaved buffer, a package below the swept folder and a file the user's ripgrep configuration would leave out |
| [`refs_unused_guard_spec.lua`](refs_unused_guard_spec.lua) | unit: `:Filetree refs unused` with `trash.confirm = false`: only files of the list, unchanged and still unused, reach the trash (a stand-in), whatever the picker hands back |
| [`refs_quickfix_focus_spec.lua`](refs_quickfix_focus_spec.lua) | unit: the quickfix list of a pick is closed: the cursor goes back to the window it was opened from, and stays where it is when it was not in the list |
| [`refs_unused_quickfix_spec.lua`](refs_unused_quickfix_spec.lua) | unit: `:Filetree refs unused <dir>` in the quickfix list: the rows left in it are the files that go to the trash |
| [`batch_cost_spec.lua`](batch_cost_spec.lua) | unit: what a batch of many items costs, counted in calls: "delete all at once" with folders and open buffers, confirming the quickfix list of references, the batch rename |
| [`large_ops_slices_spec.lua`](large_ops_slices_spec.lua) | unit: work on many entries hands the editor back between them: a large paste (also of one large folder, finished before Neovim ends), a reference update, the searches of a cut of many files (a few at a time); and costs no square, counted in calls: resolving references, an edit of a language server |
| [`paste_slices_guard_spec.lua`](paste_slices_guard_spec.lua) | unit: a paste in pieces while the check for mounted volumes runs, cut onto another drive (stand-ins): whatever breaks off, the source is whole; a later target is checked without holding the editor; quitting finishes it |
| [`trash_nested_spec.lua`](trash_nested_spec.lua) | unit: a folder and a file in it, both marked and deleted at once, and the undo |
| [`literal_names_spec.lua`](literal_names_spec.lua) | unit: names of real files and folders are taken literally, whatever characters they hold — the marker walk of `project_root` and the builtin backend of `find_files`, the winbar and statusline text of `breadcrumbs`, `term_run` (a control character is refused), stage and unstage in the view `git`, the path of `:Filetree references`, `refs unused` and `wholocks` (`~` and `$VAR` are resolved, once); ordinary names (spaces, umlauts, `~`) work as before |
| [`trash_undo_taken_spec.lua`](trash_undo_taken_spec.lua) | unit: `U` when the old place is taken again: it asks, without a yes nothing is lost, with one what lies there goes to the trash once the item is back, or stays beside it, also when the trash program deletes for good, and when something is mounted in it (Linux) |
| [`trash_unsaved_question_spec.lua`](trash_unsaved_question_spec.lua) | unit: the question of a delete names the unsaved changes in open buffers it would drop (one file, a folder above it, several items, the API) |
| [`trash_reason_spec.lua`](trash_reason_spec.lua) | unit: what `gio` or `trash-put` says when it refuses an item is passed on |
| [`line_break_name_spec.lua`](line_break_name_spec.lua) | unit: a file name with a line break does not keep a list from opening |
| [`literal_paths_spec.lua`](literal_paths_spec.lua) | unit: a folder named `$NAME` while that variable is set: references, links and the saved file list stay in it; typed text still expands, once |
| [`trash_question_keys_spec.lua`](trash_question_keys_spec.lua) | unit: the question "Delete for good?" of `d` under real keys, in a child editor: nothing pressed for the tree answers it, only `delete` typed in its second step |
| [`confirm_cancel_key_spec.lua`](confirm_cancel_key_spec.lua) | unit: in the button dialogs the letter of the way out picks the way out only and `d` picks nothing (real keys, real dialog) |
| [`git_status_folder_spec.lua`](git_status_folder_spec.lua) | unit: an untracked folder has its badge on every tree plugin |
| [`trash_undo_same_path_spec.lua`](trash_undo_same_path_spec.lua) | unit: one path deleted twice and the newer item gone from the trash: `U` leaves the older one there and says so (without a tool, gio and trash-put records, macOS, what the Recycle Bin script is told) |
| [`trash_undo_skip_spec.lua`](trash_undo_skip_spec.lua) | unit: `U` and "Skip": the delete before the last one, which stays in the history |
| [`trash_undo_parent_spec.lua`](trash_undo_parent_spec.lua) | unit: `U` when the folder of the item is gone: made again and said; refused when a part of the way is a file, or it leads elsewhere than at the delete |
| [`trash_undo_stuck_spec.lua`](trash_undo_stuck_spec.lua) | unit: `U` and an entry that cannot be brought back: the delete before it comes back in the same press, and the entry and its item stay |
| [`size_info_partial_spec.lua`](size_info_partial_spec.lua) | unit: the size of a folder `du` could not read in full, or not at all (process stubbed) |
| [`trash_delete_kept_spec.lua`](trash_delete_kept_spec.lua) | unit: `d` on a Windows drive without a Recycle Bin, one item or several, also from WSL: a file comes back, a folder and a symlink are not sent unless the drive is sure to have one, and only a yes deletes for good (PowerShell is a stand-in) |
| [`watchers_feature_spec.lua`](watchers_feature_spec.lua) | unit: `file_watcher` and `watcher_quarantine`: what they leave behind in `vim.notify`, a refused watch |
| [`native_unread_spec.lua`](native_unread_spec.lua) | integration, own tree: a folder that cannot be read any more, a tree in an editor window that stays on screen, a root that is gone and comes back, one reader of several that raises |
| [`native_preview_bytes_spec.lua`](native_preview_bytes_spec.lua) | integration, own tree: the preview of a text file with a NUL byte in it |
| [`literal_cwd_spec.lua`](literal_cwd_spec.lua) | unit: a folder named `$NAME` while that variable is set is handed to `fs.chdir` as it is |
| [`cwd_sync_tabs_spec.lua`](cwd_sync_tabs_spec.lua) | integration, own tree: the cwd follows the file of the tab one is in, not one just left |
| [`native_project_scope_spec.lua`](native_project_scope_spec.lua) | integration, own tree: a file of another project leaves the tree alone (`auto_reveal`) and is not put into an empty window next to it (`no_name_guard`) |
| [`sparse_repo.lua`](sparse_repo.lua) | not a spec: real, throwaway repositories for the `native_sparse_*_spec.lua` files, cut off from the git config of the machine, and the own tree on them |
| [`native_sparse_tree_spec.lua`](native_sparse_tree_spec.lua) | integration, own tree, real git: without a sparse checkout no program is started and the tree is the same; hidden entries in their place, dimmed, without a path; one git per work tree; `enabled = false`; other rules, a file put there by hand; special names; a linked worktree, a submodule, a sparse index; an answer that was overtaken is dropped |
| [`native_sparse_show_spec.lua`](native_sparse_show_spec.lua) | integration, own tree, real git: `<CR>` on a hidden file shows it from `HEAD`; eleven ways to write it write nothing; binary, large, LFS, symbolic link, submodule, only staged; no filter, `textconv`, file system monitor or transport of the repository runs |
| [`native_sparse_checkout_spec.lua`](native_sparse_checkout_spec.lua) | integration, own tree, real git: `gc` asks with Cancel focused and refuses without a UI; cone and non-cone mode, the rules from before stay; an untracked file in the way is never touched; special names bring back that folder and no other |
| [`native_sparse_actions_spec.lua`](native_sparse_actions_spec.lua) | integration, own tree, real git: on a hidden entry every key and every command that acts on the node says why not and changes nothing (files, cwd, clipboard, marks, windows, no program started); a command in neither list fails the spec |
| [`native_sparse_timeout_spec.lua`](native_sparse_timeout_spec.lua) | integration, own tree: a git that does not answer is stopped; nothing it said is shown, it is said once and not asked again; the same for `<CR>` and `gc` |
| [`cwd_sync_project_spec.lua`](cwd_sync_project_spec.lua) | integration, own tree: a file of another project moves the cwd, and the tree only with `follow_root` set |
| [`cwd_mode_slow_root_spec.lua`](cwd_mode_slow_root_spec.lua) | integration, own tree: `nearest` and a folder that is slow to list: nothing moves on a guess, and entering the file again follows the real root |
| [`editor_window_spec.lua`](editor_window_spec.lua) | integration, own tree: a file opened from the tree goes to an editor window of this tab |
| [`refs/`](refs/) | fixture-based: real on-disk multi-file projects, described below |
| [`MANUAL.md`](MANUAL.md) | the manual checklist for what a headless run cannot reach — real neo-tree, real floats, real clipboard |
| [`top_level_keymaps_spec.lua`](top_level_keymaps_spec.lua) | unit: the top-level `keymaps` table on the own tree and on the neo-tree adapter (stand-in) — default keys move or are switched off, the feature's own field wins, spellings, unknown names, a second `setup()` on an open tree, cheatsheet and menu hints, and the key list (`config/keys.lua`) against what the features bind |
| [`top_level_autocmds_spec.lua`](top_level_autocmds_spec.lua) | unit: the top-level `autocmds` table on both — no autocommand of a switched-off feature is left, `autocmds_enabled` wins, unknown names, a second `setup()` |
| [`install_manifest_spec.lua`](install_manifest_spec.lua) | unit: the `trash-put` entry of `docs/install.json` against the trash code (Linux only, the XDG trash without a tool) |
| [`trash_xdg_long_name_spec.lua`](trash_xdg_long_name_spec.lua) | unit: names too long for a `.trashinfo` beside them: shortened in the XDG trash, never inside a UTF-8 character, each under a name of its own, and back under the whole name with `U` (Linux) |
| [`trash_xdg_fallback_spec.lua`](trash_xdg_fallback_spec.lua) | unit: the Linux trash without `gio` and `trash-put`, on a real file system: files, folders, links and odd names go and come back with `U`; on every failure (another file system, permissions, no record, the trash itself, a mount point or a mount below, from a list of the spec) the item stays with its content and it is said; `HOME` and `XDG_DATA_HOME` are folders of the spec (Linux) |
| [`mount_guard_async_spec.lua`](mount_guard_async_spec.lua) | unit: the same check for a large tree without holding the editor: a delete for good and "Overwrite" follow only a walk that ran to the end over a tree that stayed as it was; a mount, the time limit, calling it off, a failure, a second check and a change meanwhile refuse. Devices are stubbed |
| [`mount_guard_spec.lua`](mount_guard_spec.lua) | unit: without a list of mounts (macOS, Windows) nothing is deleted or moved that reaches into another device (devices stubbed), links are not walked into, `gio` gets no folder with a mount |

## Running

The suite is run by [testing.nvim](https://github.com/WKDSteve/testing.nvim),
configured in [`.testing.lua`](../.testing.lua) (the `spec_pattern` lists the
files CI gates on: the files here carry no `_spec` suffix, and
`refs/run.lua` is a spec, not a runner). Every file is a self-running script
(dialect `script`): one child nvim per file, exit code and printed `[FAIL]`
lines are the verdict.

```
bash scripts/test.sh                      # every gated spec
bash scripts/test.sh --file keys          # only files whose name contains "keys"
bash scripts/test.sh --json ir.json       # also write the machine-readable result
```

`scripts/test.sh` finds testing.nvim, lib.nvim and ui.nvim via
`$TESTING_NVIM_DIR` / `$LIB_NVIM_DIR` / `$UI_NVIM_DIR`, `.deps/<name>`, a
sibling checkout `../<name>` or `stdpath("data")/lazy/<name>`, and exits 1
when one is missing. A single file can still be run directly, e.g.
`nvim -n --clean --headless -u NONE -l TESTS/keys.lua`.
It then has no sandbox around it, so a script that loads `filetree` or `filetree.features` starts with
[`own_dirs.lua`](own_dirs.lua) (`own_dirs_spec.lua` fails when one forgets it):

```lua
local own_dirs = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/own_dirs.lua")
-- your own data folder, for finding a plugin manager's checkouts: own_dirs.data .. "/lazy/lib.nvim"
```

All of them are headless and exit 0 on a pass. `.github/workflows/ci.yml`'s
`test` job gates on every suite in the table, `refs/run.lua` and the test sheets. It
checks out neo-tree/nui/plenary at pinned commits as siblings; the test sheets and the
seven real-neo-tree suites (`adapter_lines.lua`, `collapse_all_backends.lua`,
`group_empty_dirs_collapse.lua`, `neotree_redraw_hook.lua`,
`neotree_collapse_redraw_coalesce.lua`, `quickpick_neotree.lua`, `sort_cycle_backends.lua`)
find them there. Locally those suites look in `$<NAME>_DIR` (`$NEO_TREE_NVIM_DIR`, ...),
`.deps/<name>`, `../<name>` and the lazy.nvim directory of your editor, like the sheets. A
neo-tree, nui or plenary they find on their own is used only at the commit `ci.yml` pins
([`neotree_pins.lua`](neotree_pins.lua) reads the pins from there; their checks lean on neo-tree
internals that differ between versions): any other commit is skipped with a `note` line, and
without a pinned one the suite is `n/a`. A checkout named in `$NEO_TREE_NVIM_DIR` (etc.) or
`$FILETREE_NEOTREE` is used as it is.
All but those run against a
stub adapter and need no tree plugin; those seven need neo-tree (plus
nui/plenary/devicons, and lib.nvim) and print an `n/a` line (testing.nvim's
n/a convention: reported, not a silent pass) when they are absent; nvim-tree, which
CI does not check out, is such an `n/a` pass of `adapter_lines.lua` and
`collapse_all_backends.lua`. They need a real
backend: `adapter_lines.lua`'s line→node mapping is precisely what a stub
cannot have, `group_empty_dirs_collapse.lua` exercises neo-tree's own
merge/replace machinery (`ui/renderer.lua`'s `group_empty_dirs` branch),
`neotree_redraw_hook.lua` needs a real, controllable `require()` order against
neo-tree's own modules that a stub cannot reproduce, and
`neotree_collapse_redraw_coalesce.lua` needs a real `<CR>`-driven directory
expand (async fs-scan) and a real `renderer.redraw` to wrap-count. `MANUAL.md`
describes each in more detail and carries the lib.nvim resolution notes.

`neotree_redraw_hook.lua` deliberately reloads core neo-tree modules and
controls their `require()` order, which no other suite in this repo may
safely do once it shares a process with other neo-tree-backed checks — so it
runs in its OWN `nvim -l` process rather than being folded into
`adapter_lines.lua`.

## Test sheets

A test sheet (`sheets/<name>.sheet.lua`, format in testing.nvim's `docs/SHEETS.md`) writes a
live check down as data: the steps a machine can do run with the suite, `judge` and `manual`
are what is left for a person. `testing sheets report` lists them (review inbox).

`sheets_spec.lua` is the only busted-dialect spec here (`.testing.lua` `dialect`). The neo-tree
sheet's child editor finds neo-tree.nvim, nui.nvim and plenary.nvim via `$NEO_TREE_NVIM_DIR` /
`$NUI_NVIM_DIR` / `$PLENARY_NVIM_DIR`, `.deps/<name>`, a sibling checkout `../<name>` or the
lazy.nvim directory of the real editor, and fails naming every place when one is missing. The
snapshots were taken with the commits CI pins in `.github/workflows/ci.yml`: a local neo-tree far
from those may draw the tree differently (update with `--update-snapshots` only after checking the
pin). The sheet turns neo-tree's window-size poll (`resize_timer_interval = -1`) and filetree's
`file_watcher` off: both keep a handle alive for ever and the editor would never settle.

A sheet for a key or a command: start from `sheets/files-create.sheet.lua`, press the key as a step
of its own (`keys`, or `input` when it opens a prompt), look at the disk and at the screen, and also
press "no" and `<Esc>`. Name the key in `surface` of its functionality in `sheets/features.lua`
(`binding:<lhs>`, `binding:<lhs>@x` for Visual mode, `command:Filetree <words>`): only then
`binding_sheets_spec.lua` counts it, because `<CR>` in a dialog is not the `<CR>` of the tree.

## gaps.lua

Added in the test-coverage campaign's round 26 pass over this repo (129
`lua/` files is too large for one uniform pass — see the campaign handover
for the full accounting). Split into its own file rather than appended to
`units.lua`, which was already ~5000 lines. Same framework-free
`check`/`eq` harness and rtp/`TMP_ROOT` setup as `units.lua`.

Covers, with real (not merely load-time) assertions, in risk order:

- **fs ops / argv / error paths**: `util/conflict.lua` (collision-name
  generation, incl. dotfile and multi-dot-extension edge cases),
  `refs/pathutil.lua` (the reference engine's Windows-safe path core —
  backslash/forward-slash equivalence, case-insensitive comparison, the
  three `resolve_candidates()` target styles, `retarget()`'s per-style
  spelling, `remap_under()`'s directory-move cascade),
  `features/infra/safety/backup.lua` (real in-process copy of a file and of a
  folder tree, and prune; `lib.nvim.cross.run_argv` is stubbed only to prove
  that no program is started), `features/fileops/buffer_save`
  (force-save the adjacent editor buffer or the node under the cursor, incl.
  three no-crash error paths).
- **the refs↔fileops.nvim bridge**: a contract pin asserting
  `filetree.refs.outgoing_assets`/`outgoing_assets_mode` are still functions
  — the exact two-function presence check fileops.nvim's
  `integrations/filetree_assets.lua` uses to decide filetree.nvim is
  installed and current enough to cascade-delete assets through.
- **caching / state machines**: `features/infra/watcher_quarantine.lua`
  (enter/exit/is_active/is_path_quarantined, the `vim.notify` EPERM-swallow
  patch and its exact restore, `wrap()`'s error passthrough).
- **buffer/window lifecycle**: `features/fileops/open_replace.lua`
  (replace vs. swap, the modified-buffer refusal that avoids E89, the
  already-open-file short-circuit, the closed buffer's slot), `features/nav/layout_guard.lua`
  (a new editor window appears when the last one closes next to the tree;
  no-op when the tree itself is reported closed).
- **adapter helpers**: `adapter/mini_files.lua`, stubbed at `mini.files` in
  `package.loaded` — same pattern as the existing neo-tree adapter-helpers
  suite in `units.lua`, including the adapter's own documented doubled-slash
  quirk after a Windows drive letter.
- **no subprocess needed, previously untested**: `features/lsp/lsp_diagnostics.lua`
  (severity aggregation, incl. a directory node summing its children, and the
  default badge's prefix: the `icons` option, then the sign texts from
  `vim.diagnostic.config()`, then the `E:`/`W:` fallback) against real `vim.diagnostic.set()`; `features/compare/diff.lua` (stage/diff/
  diff_marked's exactly-2-marks gate); `features/git/git_status.lua`
  (`git status --porcelain` line parsing for every status code, incl. a
  quoted rename, against a **stubbed `vim.system`** — no real git process).

Deliberately not added in this pass (left for a later round, not because
they are exempt from the "raise coverage" goal):

- `features/system/shell_run.lua` (real `termopen`/`jobstart` terminal
  spawn), `features/system/open_with.lua` (a detached `vim.system` +
  `vim.ui.open`, meant to hand off to an OS app and not come back) — no
  stable stub seam short of replacing those vim.fn entry points wholesale.
- `features/system/pdf_create.lua`/`pdf_open.lua` — delegate to
  `util/pdf.lua`'s soft dependency on pdfport.nvim; not audited deeply
  enough this round to say whether that wrapper is cleanly stubbable the
  way the soft dependency of the old markdown-refs bridge was.
- `features/org/session.lua` — real fs read/write is straightforward to
  stub, but its `VimLeavePre`/`BufHidden` autosave timing and stdpath("data")
  override need more care than this pass's budget allowed.
- `util/usercmd.lua`, `util/progress.lua` — thin present/absent dependency
  wrappers (same shape as the existing "util.map / util.autocmd" section in
  `units.lua`); low risk, cheap to add, just not reached this round.
- `util/bind.lua` — already exercised indirectly by every feature's own
  keymap-binding tests; a dedicated suite would mostly repeat that coverage.

Round 26 also flagged `features/infra/file_watcher.lua`,
`features/nav/{auto_reveal,buffer_cycle,reveal_alt,tree_traverse}.lua`,
`features/paths/lua_require_copy.lua`, `features/search/{filter,live_search}.lua`,
and `features/ui/{window_style,window_size_cycler,cursor_hide,tree_reset,size_info,preview}.lua`
as confirmed genuinely untested beyond a load-time `require()`, for a later
round to pick up next. Round 27 (below) is that round, and closes all of
them.

### Round 27 (follow-up to round 26; still `gaps.lua`)

Closed every file round 26's list above deferred. Also re-audited round 26's
other skip reasons for rot before adding anything new: `features/system/shell_run.lua`,
`open_with.lua`, `pdf_create.lua`/`pdf_open.lua`, `org/session.lua`,
`util/usercmd.lua`, `util/progress.lua`, and `util/bind.lua` are all still
accurately described above — none gained a stub seam or a sibling-checkout
dependency since. neo-tree.nvim/nui.nvim/plenary.nvim/nvim-web-devicons are
real installs on a dev machine under `$LOCALAPPDATA/nvim-data/lazy`, and
`adapter_lines.lua`'s own candidate search already finds them there (that
suite is simply not one of the seven CI runs — it needs a real tree plugin
and prints a skip without one, which is what CI would get); nothing to close
there.

Covers, with real assertions, in risk order:

- **Windows path/separator + navigation** (highest risk: this is a file-tree
  UI with cursor/line navigation): `nav/auto_reveal.lua`'s `under_root()`
  exercised with a backslash-spelled adapter root against a forward-slash
  buffer path (both readings must agree it is inside), the `cursor_in_tree`
  guard (a forced `reveal_current()` while the cursor sits IN the tree must
  never fire `open_reveal`), and the `only_if_open` guard; `paths/lua_require_copy.lua`'s
  `copy_require_relative()` against the REAL `getcwd()` on this platform
  (Windows hands back backslashes regardless of how `:cd` was spelled);
  `nav/tree_traverse.lua`'s filesystem-root guard (walks to the real OS root
  via `fnamemodify(...,":h")`'s own fixed point, not a guessed drive-letter
  string) and its `cwd_mode.notify_manual_root` cross-feature notification.
- **keymap-bound features with no exported entry point**, driven through a
  real `filetree.setup()` plus a real `FileType`-fired tree buffer (the same
  mechanism `units.lua`'s own keymap-override tests use): `nav/reveal_alt.lua`
  (`B`, incl. the alternate-buffer-vanished guard), `ui/tree_reset.lua` (`<Esc>`
  fanning out to preview/filter/watcher_quarantine, real state checked before
  and after), `ui/window_style.lua` (statusline blanking + highlight
  isolation, incl. the WinEnter re-assert and an adapter-declared
  `filetypes`/`hl_groups` table replacing the default superset), `ui/cursor_hide.lua`
  (real `lib.nvim.ui.winhighlight` merge-in/strip-out on enter/leave),
  `ui/window_size_cycler.lua` (real window-width changes via
  `nvim_win_set_width`, incl. `2w` jumping straight to preset #2 instead of
  looping two steps, and an out-of-range count clamped to the last preset).
- **exported functions, called directly**: `nav/buffer_cycle.lua` (`<C-n>`/`<C-p>`
  cycling a REAL adjacent editor window while focus stays in the tree),
  `search/filter.lua` (extmark dimming, the native-backend-selected-but-not-installed
  fallback path this campaign's own regression note describes, and `enter()`
  via a stubbed `ui.kit.live_input`), `search/live_search.lua` (match="name"
  vs. match="path", and `commit_to_filter` handing the query to the real
  `filter` feature), `ui/size_info.lua` (real file sizes via `uv.fs_stat`,
  async directory sizes via a stubbed `vim.system` exercising the real
  POSIX/Windows command branch and its output parsing — the same seam this
  campaign already uses for `git_status.lua`), `ui/preview.lua` (float-mode
  text/hex/directory rendering in a real floating window, buffer-mode
  showing/restoring the adjacent editor window's buffer, the image/pdf
  dispatch guard with `backend = false`, buffer mode never loading a binary
  or over-`max_bytes` file (also while the cursor follows), the NUL probe for
  files of unknown type, and the exact argv of the Windows system-open).
- **libuv, for real, no stub**: `infra/file_watcher.lua` — a real
  `vim.uv.new_fs_event()` watching a real temp directory, a real file written
  into it, the debounced `adapter.refresh()` actually firing, and re-`setup()`
  not doubling its own `DirChanged` autocmd.

One genuine bug found and fixed directly, in test infrastructure rather than
shipped code: the `filetree.health` regression test above (pinned in round
26) simulates `lib.nvim.bindings.usercmd.composer` being unavailable and
calls `health.check()`, which itself does `pcall(require, "filetree")`. If
nothing in the process had required the bare `filetree` module before that
point, this was the first attempt — and `filetree.commands` requires
`composer` unconditionally (no pcall; see its own file header), so loading
`filetree` for the first time while composer is sabotaged throws for real.
`health.check()`'s own pcall swallows that fine, but Lua's module loader then
permanently caches `filetree` (and `filetree.commands`) as failed, so every
LATER `require("filetree")` in the same process fails with "loop or previous
error loading module" even after composer is restored right after — exactly
what broke this round's own `reveal_alt`/`window_style`/etc. sections the
first time *they* called the real `require("filetree")`. Fixed by clearing
those two cache entries once the health test finishes restoring its own
state, right where composer itself is restored.

Two more bugs, also in this test file rather than the plugin: `nav.reveal_alt`'s
test used `:edit` to bring a real alternate-file buffer into the SAME window
an about-to-be-current empty scratch tree buffer already occupied — Vim's own
`:edit` recycles the CURRENT buffer's number when it is empty/unnamed/unmodified,
which silently wiped the tree buffer's just-bound keymaps; fixed by editing
the other file *before* the tree buffer becomes current, and by switching a
second stand-in buffer in via `bufadd()` + `:buffer` (existing buffer
numbers, so no new-buffer-reuse) rather than a second `:edit`. `ui.window_size_cycler`'s
test resized a window that was the ONLY window in its tabpage — with no
sibling column to redistribute space from or to, `nvim_win_set_width` on it
is a no-op — fixed by adding a real sibling split first.

## refs/

Fixture-based regression tests that need real, on-disk multi-file projects —
too heavy for the unit-style checks above, which run against in-memory stubs.
Self-contained: fixtures plus a runnable `run.lua`.

Verifies the reference engine ([`lua/filetree/refs/`](../lua/filetree/refs/))
and the features that drive it: cross-file references — markdown links,
`require()`/`import` statements — must follow a file when it is renamed or
moved, and must NOT follow a similar-but-different name.

Run it from the repo root:

```
nvim --clean --headless -u NONE -l TESTS/refs/run.lua
```

For each language it copies `fixtures/<lang>/` to a scratch temp dir, renames
the "hub" module through the real feature (`smart_rename.rename_current()`
with a stubbed adapter and a stubbed `kit.input` — no tree plugin, no LSP
server, no floating window), and asserts every referencing file was rewritten
— plus a negative control that must stay untouched. It also covers the
directory-rename submodule cascade, the live-buffer patch (references in an
open buffer are patched in memory, not only on disk), the `M` move feature,
and `refs undo`.

The engine runs in `auto` mode there: the chooser is UI, covered by
`TESTS/units.lua`; this suite is about what lands on disk.

`refs/usage.lua` is the second, independent script here: it tests the batched
reference counter (`filetree.refs.usage`) on a scratch project -- once-, twice-
and never-referenced files, a look-alike name, a URL-encoded space, a file
linking to itself and a 400-path sweep that takes ripgrep's stdin pattern path --
with ripgrep and again through the walk fallback.

```
nvim --clean --headless -u NONE -l TESTS/refs/usage.lua
```

Currently covers Lua, Python, TS/JS (incl. `.tsx`/dynamic `import()`) and
Markdown (inline links, HTML `href=`, reference definitions).

To add another language: drop a `fixtures/<lang>/` tree with a project marker
file (anything in `project_root`'s marker list works — `.luarc.json`,
`pyproject.toml`, `package.json`, `Cargo.toml`, `go.mod`, ...) and add a
`LANGS` entry in `run.lua` pointing at the hub file and the files that
reference it. Note: a language needs a provider in
[`lua/filetree/refs/providers/`](../lua/filetree/refs/providers/) before a
fixture for it will do anything.
