# filetree-helper

The helper process of the own tree of filetree.nvim (`adapter = "native"`, option
`native.fs.helper`): a small read-only program the tree hands three kinds of work to, as a third tier
behind its file-system layer. Without it the tree does all of this itself. Users: see
[the helper process](../docs/FEATURES/BACKENDS.md#the-helper-process) and `:help filetree-native-helper`.
Started as a prototype to measure whether it is worth a second code base (concept section 10.6); the
numbers and the decision are below and in the task `filetree.nvim/native-fs-helper-measure`.

## What it does

One child process per Neovim, msgpack-RPC over stdin/stdout:

| Work | How | Used by |
| --- | --- | --- |
| deep listing (search) | a parallel walk with the ignore rules of `rg` (`ignore` crate); lists what `fd` lists for `native/fs/deep.lua` | `native/fs/deep.lua` |
| size of a folder | a parallel walk without ignore rules, everything counted (as `du`) | `features/ui/size_info` |
| watch of a folder tree | `notify`. Linux: one inotify watch per folder the deep listing would walk into (never `.git`, nothing an ignore file names), new folders added as they appear, plus the folders the tree names with `follow`. Windows and macOS: one recursive watch per root | `native/fs/watch.lua`, on systems without recursive libuv handles (Linux) |
| index with fuzzy match | the files of a deep listing kept in memory, current through a watch of its own; `nucleo-matcher` on up to 8 threads | nothing yet: for the pickers, the client comes with `lib.nvim.fs.helper` |
| git status | gitoxide in the process; after the first answer only the delta | nothing: measured, `git` is as fast |

Every request carries a generation number, every answer carries the generation of its request. The
protocol (version 4) is described at the top of `src/main.rs`; the Lua side is
`lua/filetree/native/fs/helper.lua`.

Protocol 4 added the index; everything of protocol 3 is unchanged in it. `index_open` reads the files
below a root once (the options of `walk`, but `follow`) and says how many there are, again after every
change. `match` gives the best rows with their score and the bytes that matched, in batches of 100, and
counts all hits; the next `match` of the same index takes the place of the one before. Every word of a
query is fuzzy and all of them are needed, a word with a capital letter is matched with its case, accents
are not folded, and an empty query lists by name. The index reads only the folders again in which
something changed, and the part below an ignore file that changed. When it cannot be watched (the inotify
limit) it still answers and says `stale` with the reason. A program of protocol 3 does not answer
`index_open` at all: ask for the protocol first (`ping`, or `--version` as lib.nvim does).

Protocol 3 added options to `walk`, the switches of `fd`: `hidden`, `follow`, `exclude` (globs),
`max_depth`, and which ignore rules count (`ignore = "gitignore"` by default, `"names"` with a list of
folder names, `"none"`; `no_ignore = true` is `"none"`). Without options a listing is what it was in
protocol 2 (measured on `E:\repos`, 60 746 files: 147 ms with both programs). `.git` is never entered.
It also lets the editor say which Lua module gets the answers (`FILETREE_HELPER_SINK`, a module path
only), so that a client outside this plugin can use the same program.

What it never does: open a socket, start a process, write to the file system, read file contents other
than ignore files and what git keeps below `.git`. It ends when its stdin closes (that is, with Neovim).

## Build, test, measure

```bash
cargo build --release --manifest-path helper/Cargo.toml
```

```bash
cargo test --release --manifest-path helper/Cargo.toml
```

`require("filetree.native.fs.helper").build()` does the build and copies the program to
`stdpath("data")/filetree-helper/`, where `"auto"` finds it (the client is `lib.nvim.fs.helper`, shared
by every plugin); without cargo it downloads the release program. It waits for cargo (a plugin
manager's build step); from a running editor `:Filetree helper build` does the same in the background
(`build_async()`, cancellable with `:Filetree helper cancel`). The CI
(`.github/workflows/helper.yml`) builds and tests it on Windows, Linux and macOS, runs
`TESTS/native_helper_spec.lua`, `TESTS/native_helper_index_spec.lua` and `TESTS/native_helper_index_budget_spec.lua` against it, keeps the programs as
artifacts and attaches them to a release for every tag `helper-v*`, with the license of `nucleo-matcher`
(MPL-2.0, `THIRD-PARTY.md`).

A downloaded program is asked for its protocol (`--version`) before it replaces anything; one that
speaks a protocol the client does not take is not installed (lib.nvim takes 3 and 4). So **raising `PROTOCOL` means tagging a
release** (`helper-v<version>` from `Cargo.toml`): until then a machine without cargo gets no
program at all and the Lua tiers serve.

```bash
nvim --clean --headless -u NONE -l helper/bench/bench.lua helper/target/release/filetree-helper 5 <root> [<root> ...]
```

```bash
nvim --clean --headless -u NONE -l helper/bench/watch.lua helper/target/release/filetree-helper
```

```bash
nvim --clean --headless -u NONE -l helper/bench/watches.lua helper/target/release/filetree-helper <root>
```

```bash
nvim --clean --headless -u NONE -l helper/bench/match.lua helper/target/release/filetree-helper <root>
```

`match.lua` types queries into an index key by key and names the slowest key. `bench.lua` times every tier from the call until the last answer is on the editor's main loop; it only
reads. `watch.lua` checks whether a change in a folder the tree never opened is reported. `watches.lua`
(Linux) counts the inotify watches the helper holds for a root and says whether the watch stood.

Without the protocol: `filetree-helper walk <root> [--print]`, `filetree-helper size <dir>`,
`filetree-helper status <root> [--print]`.

## Measured (2026-11-15)

STEVESPC (i5-12400F, 12 threads), Windows 11 and WSL 2 (ext4), the machine quiet apart from a browser
and an editor. Milliseconds, median of 5 runs (Linux: 3), from the call until the last answer is on
the main loop. `fd` and `rg` called directly; through a scoop shim each start costs 40 to 70 ms more.

| Work | Root | fd | rg | Lua | helper |
| --- | --- | ---: | ---: | ---: | ---: |
| deep listing | lib.nvim (1449 files) | 106 | 50 | 37 | 14.5 |
| deep listing | testing.nvim (836) | 84 | 36 | 25 | 8.2 |
| deep listing | tasks-vault (6872) | 134 | 69 | 137 ¹ | 16.5 |
| deep listing | 100 000 files | 378 | 256 | 158 | 55 |
| deep listing | 100 000 files, Linux | 109 | 77 | 108 | 29 |
| recursive sizes | tasks-vault | | | 817 | 16 |
| recursive sizes | 100 000 files | | | 4469 | 56 |
| recursive sizes | 100 000 files, Linux | | | 409 | 46 |
| git status | lib.nvim / testing.nvim | git 83 / 75 | | | 38 / 18 |
| git status | tasks-vault | git 90 | | | 64 |
| git status | 100 000 files, 10 changed | git 106 | | | 148 |
| git status | 100 000 files, Linux | git 70 | | | 67 |

¹ The Lua walk knows no `.gitignore`: it lists 15 460 paths there.

Recursive watch (`bench/watch.lua`): on Windows both the Lua watcher and the helper report a change in
a closed folder two levels down and in a folder made after the watch started; on Linux the Lua watcher
reports neither, the helper both.

### The watch on Linux: inotify watches (2026-11-15)

`notify` watches recursively on Linux by setting an inotify watch on every folder below the root,
`node_modules`, `target` and `.git` included. The helper sets them itself now, on the folders its deep
listing would walk into. Measured with `bench/watches.lua` in WSL 2 (ext4) on a repository with 300
folders of its own and a `node_modules` with 12 000 folders (12 304 folders with the root, `src`,
`node_modules` and `.git`):

| | recursive (before) | per folder, ignored ones left out (now) |
| --- | ---: | ---: |
| inotify watches | 12 304 | 302 |
| until the watch stands | 81 ms | 27 ms |
| with a limit of 8 192 watches | error after 8 176 watches: the tree falls back to handles per folder read for the session | 302, the watch stands (24 ms) |

The limit of 8 192 (the default of many distributions) was set for one run in a user namespace
(`user.max_inotify_watches`), the system's own stayed at 524 288.

Against the threshold of concept section 10.6 (factor 2 over tier 2 in one row, or a capability Lua
lacks): the deep listing beats `fd` by 4 to 10 times and `rg` by 3 to 5 times on every root, recursive
sizes are 9 to 80 times faster than the Lua walk, and the recursive watch on Linux is the capability.
The git status is no reliable gain (slower than `git` at 100 000 files).

Decision (author, 2026-11-15): build it out narrow, before the trial period: deep listing, sizes and
the Linux watch; the git status stays with `git`. The size row above was measured with the walk's own
sizes; the size column now uses a walk without ignore rules (everything counted, as `du`).
