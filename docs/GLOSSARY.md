# Glossary

The words this repository uses, explained as far as they matter here. It is not
a manual: each entry says what the term means in filetree.nvim and where to read
more. The keys are listed in [BINDINGS.md](BINDINGS.md).

- [Trees and backends](#trees-and-backends)
- [Root and navigation](#root-and-navigation)
- [File operations](#file-operations)
- [In the tree window](#in-the-tree-window)
- [Family libraries](#family-libraries)

## Trees and backends

| Term | Meaning here | More |
| --- | --- | --- |
| **Adapter** (backend) | The tree plugin filetree works on: neo-tree, nvim-tree, netrw, oil.nvim, mini.files or its own tree. `adapter = "auto"` picks the first tree plugin available, never the own tree. | [BACKENDS.md](FEATURES/BACKENDS.md) |
| **Own tree** (`native`) | filetree.nvim's own tree, chosen with `adapter = "native"`; no tree plugin is needed. | [native adapter](FEATURES/BACKENDS.md#native-adapter-the-own-tree) |
| **Node** | One entry of the tree, a file or a folder. Most keys act on the node under the cursor. | [CORE.md](FEATURES/CORE.md#backend-adapter-abstraction) |
| **Feature** | One switchable part of the plugin (`features.<name>`). Most are on by default; the others are opt-in. | [FEATURES](FEATURES/README.md) |
| **View** / **source** | In the own tree, the window shows one view at a time (files, buffers, git, symbols, diagnostics). A source supplies the nodes of a view and can be registered by others. | [api.md](api.md#a-source) |
| **Decorator** | In the own tree, a badge per file that another plugin supplies and that shows in every view. | [api.md](api.md) |
| **Helper** (`filetree-helper`) | A small Rust program of this repository that takes over heavy work such as deep listings and folder sizes. | [BACKENDS.md](FEATURES/BACKENDS.md#the-helper-process) |

## Root and navigation

| Term | Meaning here | More |
| --- | --- | --- |
| **Root** | The folder the tree shows at its top. `-` goes up, `+` makes the folder under the cursor the root. | [Tree Traverse](FEATURES/NAVIGATION.md#tree-traverse) |
| **CWD mode** | The policy for whether a buffer switch moves root and working directory: `follow` (default), `project`, `nearest`, `lock`, `manual`, `tree_leads`. | [CWD Mode](FEATURES/CORE.md#cwd-mode) |
| **CWD sync** | Changes the working directory to the current file's project on buffer switch. Opt-in. | [CWD Sync](FEATURES/CORE.md#cwd-sync) |
| **Project root** | The folder found upward from a file by markers such as `.git` or `package.json`. | [Project Root](FEATURES/CORE.md#project-root) |
| **Root provider** | Code another plugin registers (`filetree.roots`) to name a narrower root for a file. | [api.md](api.md) |
| **Reveal** | Moving the tree cursor to a file, expanding folders as needed. Auto-reveal does it on every buffer switch and never changes the working directory. | [Auto Reveal](FEATURES/NAVIGATION.md#auto-reveal) |
| **Quickpick** | A temporary mode that numbers the visible entries; typing a number opens one. Opt-in. | [Quickpick](FEATURES/NAVIGATION.md#quickpick-opt-in) |
| **Sidebar guard** | Moves a buffer that lands in the tree window to an editor window (neo-tree). | [Sidebar Guard](FEATURES/NAVIGATION.md#sidebar-guard) |

## File operations

| Term | Meaning here | More |
| --- | --- | --- |
| **Marks** | Nodes selected with `m`; move, copy, trash and others act on the whole set, in the order you marked them by default. | [INTEGRATIONS.md](FEATURES/INTEGRATIONS.md#marks) |
| **Stage and paste** | `c` or `x` remembers nodes, `p` puts them under the cursor's folder. Name clashes are asked about first. | [Copy / Move](FEATURES/FILEOPS.md#copy--move) |
| **Smart rename** | Renaming with `r` also rewrites the links and imports that point at the file. | [Smart Rename](FEATURES/FILEOPS.md#smart-rename) |
| **Batch rename** | The names of the visible nodes as an editable buffer; saving renames them (`<leader>rb`). | [Batch Rename](FEATURES/FILEOPS.md#batch-rename) |
| **Reference engine** | Finds what points at a moved, renamed or deleted file and offers to update it, per language (**provider**). `:Filetree refs undo` reverts the last batch. | [References](FEATURES/FILEOPS.md#references) |
| **`REF!`** | What a Markdown link to a trashed file can be replaced with, so the break stays visible. | [References](FEATURES/FILEOPS.md#references) |
| **Trash** | `d` moves to the system's trash, `U` brings the file back. | [Trash](FEATURES/FILEOPS.md#trash) |
| **Safety backup** | An opt-in copy of a file made before a destructive operation such as a smart rename or a delete, with a limit per file. | [Safety / Backup](FEATURES/CORE.md#safety--backup) |
| **Dry run** | Copy/move, batch rename, trash and safety backup only say what they would do (`:Filetree trash dry-run` and the like). | [FILEOPS.md](FEATURES/FILEOPS.md) |

## In the tree window

| Term | Meaning here | More |
| --- | --- | --- |
| **Preview** | Shows the node under the cursor without opening it. | [UI.md](FEATURES/UI.md#preview) |
| **Filter** / **live search** | `/` narrows the listing as you type; `gs` jumps between matches and keeps everything visible. | [SEARCH_AND_PATHS.md](FEATURES/SEARCH_AND_PATHS.md) |
| **Link marker** | `⇢` on a symlinked node, `⇢!` when its target is gone (neo-tree and the own tree; elsewhere the plain sign; none on mini.files). | [UI.md](FEATURES/UI.md#link-marker) |
| **Cheatsheet** | `?` lists the keys bound on this tree buffer, including other plugins' keys and keys two actions claim. | [UI.md](FEATURES/UI.md#cheatsheet) |
| **Context menu** | The right-click menu with filetree's actions. | [menu.md](menu.md) |
| **Health check** | `:checkhealth filetree`: adapter, dependencies, tools and backups. | [troubleshooting.md](troubleshooting.md) |

## Family libraries

| Term | Meaning here | More |
| --- | --- | --- |
| **lib.nvim** | Shared base of the plugins of this family: command layer, notifications, file writes, progress. | [lib.nvim](https://github.com/WKDSteve/lib.nvim) |
| **ui.nvim** | Draws the input prompts, choosers, viewers, preview float, cheatsheet and context menu (`ui.kit`, `ui.contextmenu`). Required. | [ui.nvim](https://github.com/WKDSteve/ui.nvim) |
| **testing.nvim** | Test runner of this family; runs the specs headless. | [testing.nvim](https://github.com/WKDSteve/testing.nvim) |
