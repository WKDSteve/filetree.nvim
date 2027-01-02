# File operations

Creating, editing, moving and opening nodes from the tree — the mutating
half of filetree.nvim, as opposed to [NAVIGATION](NAVIGATION.md)'s
read-only movement around it.

## Smart Create

`a` creates a file or directory under the cursor, template-aware — typing
a trailing `/` creates a directory, anything else a file, with parent
directories created as needed. A new file is written right away, also when
it is empty, and opened in an editor window; a name that already exists just
opens that file and leaves its content alone. An absolute path is taken as it
stands and a leading `~/` is the home folder (`./~/x` for a folder of that
name). Where nothing can be created (no permission, a file where a folder has to
be, a name that is too long) the message says why. Afterwards the tree cursor is
on what was created (for `a/b/c/`, on the outermost new folder `a`); with
the cursor on a collapsed folder, that folder is opened first.

- **Module:** `lua/filetree/features/fileops/smart_create/`
- **Keymaps:** `a`

## Copy / Move

Stage one or more nodes with `c` (copy) or `x` (cut), then `p` to paste
them under the cursor's directory — the same stage-then-paste model as a
system file manager, works across multiple marked nodes at once.

If any staged item's name already exists at the paste target, a prompt
appears before anything is touched: **Overwrite** (replaces the existing
item — backed up first when `use_safety` is on), **Keep both** (pastes
alongside it as `name (2).ext`), **Skip** (leaves that item out of this
paste; a skipped cut stays staged so you can resolve it and paste again
instead of it silently vanishing), or **Cancel** (aborts the whole paste,
nothing is touched). No conflicts means no prompt — pasting into an empty
or non-colliding directory behaves exactly as before.

"Overwrite" replaces only what was there when it was asked. A target that appeared or changed since (a download that
finished while a large item before it was copied) is left alone, counted as failed and named; its source stays. This
holds for a move (`M`) as well. The single "Overwrite" of a rename is the same: a target that changed while the
question was open stays.

"Overwrite" leaves alone a target that is a mount point or has something mounted
below it, since the replaced item is deleted (how that is told: see
[what is mounted](#what-is-mounted)):
nothing is deleted or moved, the source stays, and a message says why. This holds
for a move (`M`) as well. A link to a mount point is replaced, it is only the
link.

A multi-item paste shows a progress indicator (current item, N/M, final
summary) via `lib.nvim.progress` — see
[Progress indicators](../configuration.md#full-option-reference)'s
`progress_style` option (top-level `require("filetree").setup({...})`
config, not per-feature).

A paste of more than 20 entries (files of a copied folder count) that takes
longer than a moment goes on in pieces: the editor takes input in between,
and a second paste is refused until the first is done. Quitting Neovim
finishes it first.

A cut+paste is a move, so it runs the [reference engine](#references)
too — the scan starts when you press `x`, and overlaps with you navigating
to the paste target. A copy never breaks a reference (the original stays
put), so copies are not scanned.

Staged nodes are marked in the tree with a ` C`/` X` overlay. That marker
is drawn on the node's own line, so it needs the adapter to resolve a line to
a node (see [Backends](BACKENDS.md#line-resolved-decorations)): every backend
does (netrw only in its thin listing). The staging and the paste itself work
without it.

**A cut or copy item that cannot actually be transferred is reported, not
silently dropped.** A Windows sharing lock (a file-explorer window, a search
indexer or an AV scan still holding the item open) can outlast the
automatic retry — when it does, the paste reports exactly which item
failed and why (`Failed: <src> → <dst> (<reason>)`), instead of just
showing a bare `Pasted 0/1 item(s)` with no indication that anything went
wrong. A failed cut item stays staged so you can resolve the lock and paste
it again.

**Copying a symlink copies the link, not its target.** A staged symlink —
file or directory — pastes as a new symlink pointing at the same target,
instead of being silently dereferenced into an independent copy of whatever
it points at. This matters most for a symlinked *directory*: without it,
pasting one would deep-copy everything behind the link (potentially huge,
and unboundedly recursive through a symlink cycle, since a real directory
tree cannot have one but a naive walk following links does not know that).
An ordinary (non-link) directory or file still copies its actual content, as
always.

**What cannot be read is not copied.** A folder that may not be listed, or a
file in it that may not be read, ends the copy of that item with the reason; it
never counts as an empty folder. A named pipe or a device is refused as well,
reading one would hold the editor. A copied folder keeps the access rights of
its source (less what the umask takes away): a private one stays private.

- **Module:** `lua/filetree/features/fileops/copy_move/`
- **Keymaps:** `c` (copy), `x` (cut), `p` (paste)
- **See also:** [Move](#move) (`M`) for the one-prompt variant

## Move

`M` moves the node under the cursor — or every marked node — to a
destination typed into one prompt, instead of the cut / navigate / paste
round trip. `<Tab>` completes directories; the destination can be relative
to the cwd, absolute, or `~`-prefixed.

What the destination means depends on what is moving:

- several nodes, or a destination that already **is** a directory → the
  items move *into* it under their own names;
- a single node and a destination that doesn't exist yet → that becomes
  the node's new full path, so `M` doubles as move-and-rename (typing
  `docs/Test.md` for a `Test.md` at the root does both at once).

A destination directory that doesn't exist is offered for creation rather
than silently created, and name collisions ask **Overwrite / Keep both /
Cancel** (a paste also offers **Skip**).

References are handled by the [reference engine](#references) below: the
scan starts the moment you press `M`, so it runs while you are still
typing the destination.

### When an item is in use

A move, a cut and paste, a rename or a batch rename that fails with `EBUSY`
says what is in the way, as far as that can be found out:

- the folder is, or contains, the working directory of this Neovim: `:cd`
  elsewhere first;
- on Windows, the programs that hold the file, by name and PID;
- on Windows, a folder nobody could be named for: usually a terminal that did
  `cd` into it.

- **Module:** `lua/filetree/features/fileops/move/`
- **Keymaps:** `M`
- **Commands:** `:Filetree move [destination]`

## Batch Rename

`<leader>rb` opens an edit-buffer listing every node in view; editing a
line and saving renames the corresponding file — a bulk rename express
lane for renaming several files at once without one prompt per file.

- **Module:** `lua/filetree/features/fileops/rename_batch/`
- **Keymaps:** `<leader>rb`

## Smart Rename

`r` renames the node under the cursor and updates every LSP reference to
it project-wide, the same guarantee an IDE's "rename symbol" gives you,
applied to a file/module rename instead of a variable.

The prompt holds the present name. For a file with an extension the cursor
stands right before the extension, so typing changes the name only; for a
folder, a name without an extension and a dotfile like `.gitignore` it stands
at the end.

Whatever the language server does *not* rewrite — markdown links always,
plus `require()`/`import` statements when no server handled the rename
(for Lua that is always, since lua_ls never implements
`workspace/willRenameFiles`) — is picked up by the
[reference engine](#references).

When an edit of a language server cannot be applied, the file is not renamed
unasked. A message names the server, the reason and every file that is changed
by now (`not saved` for a buffer), and one question follows: **Cancel** (the
default) or **Rename the file only**. The servers are taken one after the other
and the first failure ends it, so nothing more is changed before the answer;
what is changed already stays so, also after Cancel. Without a UI the file is
not renamed, and `rename_current(on_done)` hands the reason to `on_done`. A
server that answers with an error or not at all has changed nothing: the file
is renamed, with a warning.

- **Module:** `lua/filetree/features/fileops/smart_rename/`
- **Keymaps:** `r`

## Create From Template

- **Tab:** true
- **Module:** `lua/filetree/features/fileops/create_from_template/`
- **Keymaps:** `A` (smart_create's `a` counterpart), `:Filetree template`

Press `A`, or run `:Filetree template`. Workflow, in order:

1. **Pick a template first.** The full list, grouped under `[custom]`/
   `[builtin]` headers when both kinds exist (plain, unlabelled list
   otherwise — see "Display grouping" below).
2. **Filename, pre-filled.** You're then prompted for the new file's name,
   defaulted to the picked template's own filename (extension included).
   Fixes the old name-first flow's actual bug: typing a name first and only
   *filtering* the picker by its extension didn't stop you from falling
   through to a mismatched template anyway (e.g. `check.md` with a C++
   template's content) — the file's extension and its content could
   disagree, and the buffer opened with the wrong filetype. Pre-filling from
   the template keeps them in sync by default; change the base name (or the
   extension, deliberately) before submitting. Surrounding whitespace is
   trimmed, a name with a subdirectory (`sub/x.lua`) creates the missing
   parent directories, and a name ending in `/` (no filename) is refused.
3. **Created and opened.** Variables substitute against the real
   destination, then the file is created and opened.

**Built-in templates** ship with filetree.nvim itself, several per common
language: Lua (`lua_module`/`lua_class`/`lua_spec`/`lua_types`; stored as `*.lua.tpl` on disk so no Lua tool takes them for source, the picker still lists them as `lua_class.lua` etc. and, through pickers.nvim, previews them with Lua highlighting: filetree registers a `*.lua.tpl` rule scoped to its own template directory with `vim.filetype.add`, since a bare `*.tpl` is smarty to Neovim),
TypeScript/TSX/JS, Python, Go, Rust, C#, C/C++, Zig, JSON, Markdown, YAML,
TOML, shell/PowerShell, HTML/CSS, WAT.

**Display grouping.** Once you've added your own templates, the builtin
picker groups the list under a `[custom]` and a `[builtin]` header instead
of tagging every single built-in entry — repeating a `[builtin]` marker on
every row not authored by you was pure noise once the list mixes both.
Headers only appear when both kinds exist and are never selectable
(`<Up>`/`<Down>`/`<C-n>`/`<C-p>` step over them; a header that still gets
submitted re-opens the picker rather than closing it); a
directory with just built-ins (the default, before you've added any of your
own) stays a plain list. The pickers.nvim path (`prefer = "telescope"` etc.)
shows a flat, ungrouped list — a fuzzy-match item list has no room for
non-selectable header rows.

**Add your own** by dropping a file into the template directory (default
`stdpath("data")/filetree/templates/`) — its filename becomes the
template name — or call `M.add_template(name, content)`. A user template
with the **same name** as a built-in shadows it entirely, which is how you
customize a shipped default.

**Reorder** while the picker is open with an empty filter:
`<M-j>`/`<M-k>` move the highlighted template down/up, persisted
immediately to a `.order.json` sidecar in the template directory. A
never-reordered or newly-added template is appended alphabetically after
the ones with an explicit position. A move never crosses the
`[custom]`/`[builtin]` boundary — the persisted order is itself kept
grouped custom-then-builtin, in step with the display.

**Variables:** `${filename}` (basename, no extension), `${ext}`,
`${date}`/`${year}`/`${month}`/`${day}`/`${time}`, `${author}`
(`config.author`, else `$USER`/`$USERNAME`), and `${module}` — for a
destination under a real `lua/` directory, the canonical Lua module path
(`lua/plugins/test.lua` → `plugins.test`) via
`lib.nvim.lua_ls.get_module_path`; otherwise a generic dotted path from
the project root for any language (`src/foo/Bar.cs` → `src.foo.Bar`).

```lua
local tpl = require("filetree").feature("create_from_template")
tpl.list()                   -- all templates, in display order
tpl.add_template("go_test.go", "package ${filename}\n")
tpl.move("go_test.go", -1)   -- same as pressing <M-k> on it
```

## Trash

Cross-platform trash with undo — `d` to trash, `U` to undo, `<leader>th`
for trash history. How far back that reaches is `features.trash.max_history`
(default 50, `0` = unlimited): a preference, not a limit protecting
anything, since the history is a small JSON file. Marking multiple nodes and
trashing them opens one batch confirmation instead of one prompt per
file, and force-closes any open buffers backed by the deleted paths so
they don't linger as edits-to-nowhere. When one of them has unsaved changes
the question says so: `U` brings back the file as it was saved last, not what
was typed since. Same progress indicator
as Copy / Move above, for both the "delete all at once" and "confirm
each individually" batch paths.

**When references are checked.** `d` looks for links to the deleted file (and
for the assets it links to) before the question about that one file: a single
marked node or the node under the cursor, and each file of "Confirm
individually". "Delete all at once" checks none of this, and its question says
so. With `trash.confirm = false` (or `confirmations = { delete = false }`)
`d` does not ask before it deletes, and checks nothing: no links are searched
or rewritten, no assets are deleted along, also with `refs.on_delete = "auto"`.
The separate check of a selection from `:Filetree refs unused` stays ([below](#references)).

`features.trash.mode` is `"trash"` by default — Windows Recycle Bin (via
`Microsoft.VisualBasic.FileIO.FileSystem`, not the Explorer delete verb,
which triggers a confirmation dialog no headless PowerShell script can
answer), macOS Finder/Trash, or `gio trash`/`trash-put` on Linux. In WSL a file below `/mnt/<drive>` goes
to the Windows Recycle Bin, a file of the Linux file system to the Linux trash
(Windows sees it as a `wsl.localhost` network path, which has no Recycle Bin and
would be deleted for good); `U` restores from the same place.

On Linux without `gio` and `trash-put` the plugin moves the item to the XDG
trash itself (`$XDG_DATA_HOME/Trash`, by default `~/.local/share/Trash`), with
its record, so `U` and a file manager can bring it back. It
is one rename: the item goes whole or stays where it is, and a message says why.
It is never copied and never deleted. It stays, among others, when it is on
another file system than that trash (a trash on that drive needs `gio` or
`trash-put`), when it is the trash, lies in it or holds it, and when it is a
mount point or something is mounted below it (emptying the trash would remove
what is on that file system; the same is asked before `gio` and `trash-put`). A
link to a mount point goes, it is only the link.

A name of more than 245 bytes leaves no room for the record beside it: the item
has a shorter one in the trash. The record keeps the whole path, so `U` and a
file manager bring it back under its own name.

`U` brings an item back the same way on Linux, also where `gio` could not: with
one rename. When something lies at the old place nothing is overwritten, and when
that place is on another file system than the trash by now the item stays in the
trash, so `U` can be pressed again.

Windows deletes for good, and calls it a success, where there is no Recycle Bin:
on a network drive with a letter, on many USB sticks, when the bin is switched
off, for an item larger than the bin, and for a folder with a path of 260
characters or more in it. `d` does not let that pass, for one item or many, also
on a Windows drive seen from WSL:

- A file has a second hard link beside it (`name.keep-…`) while the program
  runs. When it would have been lost it is put back.
- A folder, a symlink, or a file where there are no hard links (exFAT) is only
  sent when the drive is sure to have a bin: a local fixed drive (as Windows
  reports it) whose bin is not switched off and is large enough for the item.
  When that cannot be found out it stays where it is.
- The files in a folder are added up for that, up to the size of the bin, by the
  PowerShell that deletes it: a folder with very many files takes some seconds
  longer. A linked folder in it is not followed. A file that cannot be read means
  "too large".
- What counts is the size of the bin, not what is free in it: Windows makes room
  by throwing out the oldest items.
- On a network drive and from WSL the number of links can be out of date. A
  file is only sent there like a folder, so on a network drive never without
  the question, and when it is not clear what became of it the second link
  stays and the message names it.
- A name that ends in a dot or a blank, which WSL can make, is refused: Windows
  reads `x.` as `x` and would take the item beside it.

A USB hard disk is such a fixed drive to Windows, with a Recycle Bin of its own,
so `d` works there as on the built-in disk. A USB stick is a removable drive: it
has none, and the question comes.

What stays is then listed in one question, "Delete for good?", with "Cancel"
focused. The other button only opens a line in which `delete` has to be typed, so
no key pressed for the tree in the meantime can answer it. Without that word, or
without a UI to ask in, it stays and the message says why. The same when something
else lies there by the time the word is typed (another file or folder, or the file
was written to). This question also comes with `confirm = false`. What is deleted
that way has no `U`.

`U` only brings back the item of that very delete. The trash holds files of
every folder, so a name alone never decides, and neither do the original path
and the time of the delete: one path deleted twice within a moment has two
items. Linux and macOS compare the file itself, noted before the delete (its
inode and device; for an item the trash had to copy from another file system,
the time it was last written and a file's size). The Windows Recycle Bin, also
from WSL, is asked for the path, the time of the delete (not from WSL, whose
clock can lag), and the item's last write time and a file's size. So an older
delete of a path never comes back in place of a newer one that is gone. When
nothing in the trash is certain to be it, nothing is moved and the message says
so; restore it by hand from the system's trash then.

A document and the assets deleted along with it
([Cascade-delete-assets](#cascade-delete-assets)) are one delete: one `U` brings
all of them back, the document first, and says so once. What cannot come back is
named per path ("Restored 2 of 3, open: …"), the others come back all the same,
and what is still in the trash stays in the history for the next `U`. Every
taken place is asked about before anything is touched: "No" leaves only that one
item in the trash, "Skip" passes over the whole delete. What had no history
entry, because there was no trash for it (or `mode = "permanent"`), is named:
by the delete itself and again by `U`. A `U` pressed while the assets are still
going brings back what is gone by then and stops the rest from being deleted. An
asset that is with the trash program at that moment still goes; it is named,
stays part of that delete, and the next `U` brings it back. `max_history` counts
items, but never cuts such a delete in two: it leaves the history as a whole,
and the newest one stays whole even when it is larger.

A last delete that cannot go back does not block the ones before it: the question
described next then has a third answer, "Skip", which goes on with the delete
before it and names that one. The skipped one stays in the history, and the next
`U` comes to it first.

A delete that cannot be brought back (its item is gone from the trash, say) does
not block the ones before it either: `U` says why, keeps the entry and what is in
the trash, and goes on with the delete before it, from another place: an older
delete of the same path is not put where the newer one belongs, and stays in the
trash. The next `U` tries it again first. It stops there instead when the system's program did not start, did not
finish or was stopped: what that one did is not known.

A folder that is gone by then is made again, and the message names it. When a
part of the way is a file now, or the way does not lead to the same folder as at
the delete (a symbolic link is new on it, or gone from it), `U` refuses: nothing
is moved and the item stays in the trash.

When something lies at the old place again, `U` asks whether to replace it, with
"No" focused. Without a yes (or without a UI to ask in) nothing is touched and the
delete stays the next one to undo.

With a yes, what lies there is renamed to `name (replaced <time>).ext` beside
it, the deleted item is restored, and then the renamed one goes to the trash. It
is a delete of its own: the next `U` brings it back under that name, beside the
restored item. When the restore fails, it goes back to its place.

It only goes to the trash when that is sure to keep it; otherwise it stays
beside the restored item, and a message names it. It stays on another file system
than the trash (Linux, macOS), when it is a mount point or something is mounted
below it, and on Windows when it is a folder or a symlink,
or lies on a drive without a Recycle Bin (a network drive, many USB sticks).
Only `mode = "permanent"` deletes it for good, once the item is back. The
question says what will happen.

Nothing is deleted for good that is a mount point or has something mounted below
it: the delete would go on into that file system. That holds for `d` and for what
`U` replaces; a link to a mount point is removed, it is only the link.

#### What is mounted

Linux has a list of it (`/proc/self/mountinfo`). Without one (macOS, Windows) the
folders of the tree are walked first, without following links: a folder on
another device than the one that holds the tree counts as mounted (a Windows
volume mounted into a folder, a disk image below a macOS folder), and a folder
that cannot be read is a refusal too.

That walk takes seconds in a large tree (20,000 folders: a few seconds). Before
a delete for good, "Overwrite", the replacing `U` and a move into the macOS trash
it does not hold the editor: it runs a slice at a time, a message says what is
being waited for, and the operation follows when the whole tree has been looked
at. Nothing is deleted or moved when the check does not get that far (it fails,
takes longer than two minutes, is called off, or Neovim closes), and nothing when
something changed in the folder meanwhile: a file written or moved there from
this Neovim, or something added to or taken from the folder itself. What another
program changes deeper down while the check runs is not seen. A second operation
on a folder that is still being checked is refused. The built-in XDG trash and
`gio`/`trash-put` still ask in one go, which matters only on a Linux without
`/proc`.

Set `features.trash.mode` to `"permanent"` to skip the OS
trash and delete for good instead — no shell, same libuv/Vim-builtin
primitive the "Overwrite" paste resolution uses. Opt-in on purpose: a
permanent delete has no `U`/history entry to fall back on, so the confirm
dialog's wording changes to make that explicit ("Permanently delete
(cannot be undone)?") rather than sharing the "Send to trash?" phrasing.
Only what the question was about is deleted: a file or folder that was replaced
at that path meanwhile (a checkout, a sync, another Neovim), or a file written
to, stays, and a message says so. What happens inside a folder while the
question is open is not seen.
A delete for good that takes more than the one file asked about wants `delete`
typed: "Delete all at once" for several marked nodes, and a document that takes
assets with it (the question names how many; with `on_delete = "auto"` too). One
file alone stays a yes or no, and a dry run asks for no word.

The question for several marked nodes has "Cancel" focused, and a second `d`
pressed too quickly does not answer it: it ignores letters and digits for half a
second, and no button of it is picked with `d`. `c` is "Cancel": in every dialog
with buttons the way out takes its first letter before any other button does.

On Windows, "delete all at once" for several marked nodes runs the whole
batch through a single PowerShell process instead of spawning one per
file — spawning `powershell.exe` (plus its .NET startup) per file is what
made trashing a couple dozen marked files visibly slow. macOS and Linux
batch the same way, one `trash`/AppleScript/`gio trash`/`trash-put`
call for the whole batch instead of one per file — cheaper to begin with
there (no COM/.NET startup), but no reason to pay per-process overhead N
times over when the backend already accepts a list of paths in one call.

When something links to the file being deleted, the plain yes/no becomes a
chooser — **Delete + remove refs** (blanks the dangling links to `REF!`),
**Inspect first** (pick which ones), **Delete, keep refs**, **Cancel**.
Backing out of the pick (`<Esc>`; in the quickfix fallback close the list or
`:Filetree mdrefs cancel`) deletes nothing and brings the chooser back.
The same chooser comes, without any dangling link, when assets would go with
the file ([Cascade-delete-assets](#cascade-delete-assets)); **Inspect first**
then lists them: `<CR>` ticks or unticks an asset and takes the action of the
last two rows (**Trash file + n asset(s)**, **Back**), `<Esc>` leads back with
nothing deleted, and the list takes no key for half a second after it opens.
Leaving its window cancels the delete.
With `mode = "permanent"` the row, and the first button of the chooser, read
**Delete file + n asset(s) permanently** (with nothing ticked: **Delete file
only, permanently**), and `delete` has to be typed wherever assets go. A list
longer than the window says in its footer how many ticked assets have not been
on the screen yet (`12 more below`, `3 more above`). Where nothing but kept
assets and no link is found, the plain yes/no stays and says that they stay and
why ("2 assets stay: referenced elsewhere").
Undoing such a delete with `U` restores the `REF!` markers along with the
file. See [References](#references). For a large batch, the reference
rewrite can still be in flight when `U` fires — undo does not wait for it.
`U` still restores the file immediately; if the rewrite finishes after that,
a warning names how many references it touched and points at
`:Filetree refs undo` to revert those separately.

`:Filetree trash dry-run` covers that reference rewrite too, not just the
delete: it reports what *would* be marked and writes nothing. It is the one
part of a delete that touches files the user did not select, so a dry-run
has even less business making it than the delete itself — and every line of
a dry-run, down to the closing summary, reports in the conditional, so
nothing in the output reads as though it had happened.

A dangling symlink (its target no longer exists) can still be trashed —
the existence check that gates `d` reads the dirent itself
(`filetree.util.conflict.exists`, `fs_lstat`-aware), not just
`filereadable`/`isdirectory`, both of which follow the link and see nothing
through a broken one.

- **Module:** `lua/filetree/features/fileops/trash/`
- **Keymaps:** `d`, `U`, `<leader>th`
- **Config:** `features.trash.mode` (`"trash"` | `"permanent"`, default `"trash"`)

## Dry run for copy/move and batch rename (2026-08-24)

`:Filetree copymove dry-run` and `:Filetree renamebatch dry-run` toggle
`dry_run` at runtime, logging the plan instead of executing it.

`trash` and `safety` already had such a toggle; copy/move and batch rename
had `dry_run` as a config key only, so previewing meant editing the config
and reloading. That asymmetry was the wrong way round — these two are the
destructive *bulk* operations you most want to see once before letting them
run. Closes the flag/option audit's entry.

The command is `renamebatch`, not `rename`: `rename` is already a leaf
command that opens the batch-rename buffer, and declaring a table under the
same key would simply be overwritten by it.

- **Module:** `features/fileops/copy_move/init.lua`,
  `features/fileops/rename_batch/init.lua` (`toggle_dry_run`)
- **Usercmds:** `:Filetree copymove dry-run`,
  `:Filetree renamebatch dry-run`

## References

Moving a file breaks everything that pointed at it. The reference engine
(`lua/filetree/refs/`) is the one place that knows how to fix that, and
**every** mutating feature above routes through it — smart rename, batch
rename, the `M` move, cut+paste, and trash.

### What happens

1. The scan starts the moment you press the key, while the file is still
   at its old path — so it overlaps with you typing a new name or
   navigating to a target, and can never miss a reference because the file
   moved out from under it.
2. The move/rename runs strictly after that scan finished.
3. Each found reference is re-expressed for the new location, preserving
   how it was written: an absolute link stays absolute, `./x` keeps its
   `./`, an aliased TypeScript import stays aliased, an extensionless
   specifier stays extensionless.
4. You get one chooser for the whole operation, across all languages:

```
7 reference(s) in 4 file(s) (5 markdown, 2 lua)
  ▸ Update all
  ▸ Select…       → picker (Telescope / fzf-lua / quickfix), Tab to multi-select
  ▸ Show diff     → read-only unified diff, then back to this chooser
  ▸ Leave as-is
```

It opens when the scan is done, so "Leave as-is" is focused, and letters and
digits are ignored for half a second.

Every rewrite is content-verified at the exact byte range the scan
recorded, so a line that changed in the meantime is skipped rather than
corrupted; a file that is open in a buffer is patched **in that buffer**
(and written back only if it had no unsaved changes). `:Filetree refs
undo` reverts the last batch of rewrites.

The undo is verified the same way: each entry keeps both the line's
pre-rewrite content and what the rewrite wrote, and restores only while
the line still holds the latter. A line edited since — by hand, or by a
later rewrite that touched the same line — is left alone and reported as
skipped, rather than silently replaced with a version from before the
edit. That matters most for the `U` path below, which can revert an apply
made long ago on files the user has been editing since.

Every path the engine carries is normalized to forward slashes the moment
the candidate list is built, so the file it reports is spelled the same way
whether ripgrep or the built-in walk found it — and the file list in the
chooser and its notifications reads `lua/proj/a.lua` on every OS, never
`lua\proj\a.lua`.

When the change spans more than eight files, the rewrites (and an undo of
them) run in chunks across event-loop ticks with the same optional
`lib.nvim.progress` indicator the paste and trash flows use
(`updating references… N/total`), so a project-wide rename never freezes
the editor. A smaller change is applied synchronously, as before.

Deleting is the mirror image: trash offers to blank the now-dangling
markdown links to `REF!` before the file goes, so the break is visible
instead of silent. Code references are deliberately left alone there —
a `require("REF!")` is worse than an obviously stale one. The question names
the files that still hold one ("2 files still refer to it and will not be
changed: a.py, b.py"), for every provider that is on, so for TS/JS only with
`providers.ts_js`. "Delete all at once" on several files looks nothing up.

Undoing that delete undoes both halves. A delete is two mutations — the
file goes to the trash, and the references pointing at it become `REF!` —
so restoring the file with `U` (or `:Filetree trash undo`) also reverts
exactly that rewrite, rather than handing back a file every link still
calls broken. The trash history entry keeps the undo token of its own
rewrite, so this stays correct even when unrelated renames pushed newer
reference updates on top in the meantime, and when the cascade trashed
orphaned assets right after the file. The refs go back only once the file
itself is actually back; a restore that failed leaves the markers alone.
References that can no longer be restored — already reverted by hand with
`:Filetree refs undo`, or dropped off the bottom of the `refs.undo_depth`
stack — are reported instead of silently skipped, since those stay broken.

### Reference reports

The same engine, asked on demand instead of at the moment of a rename or
delete. Both reports are read-only and run whatever `refs.enabled` /
`refs.on_*` say; only `refs.providers` decides which languages count.

`:Filetree references [path]` lists every site that references the file
under the cursor (or `path`, or the focused buffer's file) — a popup headed
`N References: name`, one row per site (`relative/path:line  text`), `<CR>`
jumps there (into an editor window, never the tree's). A file nobody
references only gets a `0 references` message. `--picker` (or
`refs.report.view = "picker"`) shows the same list in telescope / fzf-lua /
the quickfix list instead, following `refs.picker`. A directory as target
runs the unused report below.

`:Filetree refs unused [dir]` answers "which screenshots does nothing point
at any more": it sweeps `dir` (default: the node under the cursor, else the
asset roots `assets/` under the project root), counts the references to
every file in one pass and offers the files with none in a picker. Select
some (`<Tab>`, `<C-a>` for all; in the quickfix fallback delete the lines
you want to keep and run `:Filetree mdrefs confirm`) and they go through the
trash feature — its confirmation, undo history and buffer cleanup apply,
never a bare unlink.

- Only asset-like files are considered by default (`refs.report.extensions`,
  else the extension list of `refs.outgoing_assets`); `--all` lifts the
  filter.
- A file only counts as referenced when a scanned file points at it. A
  screenshot referenced from, say, a `.rst` page shows up as unused: the
  summary names the providers that ran (`[scanned: markdown, lua]`), so the
  blind spot is visible. Review the list before trashing.
- The count reads hidden files (`.github/`), UTF-16 files and buffers with
  unsaved changes, and ignores a ripgrep configuration file of your own, which
  could leave files out.
- `refs.report.max_files` (default 5000) caps one sweep; past it the list is
  cut and a warning says so.
- The sweep searches the widest project around the folder (below), so a file
  of a package that only another part of the repository uses is not offered.
  It also searches every package between that and a listed file, so a link
  relative to the root of a package below the swept folder counts.
  `:Filetree references` keeps the nearest project.
- A cancelled sweep, a folder the search cannot list, a referrer that cannot be
  read, a failing reference provider, or a setup with every provider turned
  off, never offers anything — a partial result would call referenced files
  unused. The message names the file or provider and the folder searched. A ripgrep run that dies falls back to the walk for
  the same reason.
- With no project around the folder (no root marker and no git repository above
  it, below the home folder) nothing is offered: a file one level up could use
  what looks unused. The message says `no project found, searched only in
  <folder>`. Put a marker there, or set `refs.scan.root = "cwd"` to say that the
  cwd is all there is.
- `build/`, `dist/`, `target/` and `vendor/` are not read (generated or
  third-party files). The result names the ones the project has, so that a file
  only they use does not surprise. In a very large tree a deeply nested one can
  go unnamed.
- In a slow folder the sweep waits until the project root is known, and offers
  nothing when it stays unknown.
- The selection is checked once more before it goes to the trash, also with
  `trash.confirm = false`: a file that is not in the list, was changed,
  replaced or renamed since, or is referenced by now stays, and a message
  names it.

The `I` popup shows the same count for a file: see [Node Info](UI.md#node-info).

### Cascade-delete-assets

The opposite direction of the same delete: `refs.outgoing_assets` looks at
what the file *about to be deleted* itself links out to and offers to delete those
targets too, once nothing else still references them — a markdown note
linking to `assets/shot.png` deletes the screenshot along with the note
instead of leaving it orphaned. Three checks gate every candidate: it must
resolve under a configured assets root (`{"assets"}` by default, checked
relative to the linking file's own directory first, then the project root),
its extension must be on an allowlist (image/video shapes; never a
denylist — an unrecognized extension is never offered by accident), and no
OTHER surviving file may still reference it.

**An asset is only offered when it is a proven orphan.** Anything less keeps
it, says which file or folder stands in the way and why, and never deletes it,
in `on_delete = "auto"` too:

- another file links to it;
- another file so much as **names** it. Beyond the link syntax the reference
  providers know, every text file is searched for the file name: HTML, style
  sheets, source code, front matter, wiki embeds, hidden files, ignored
  Markdown files and buffers with unsaved changes. A name is harmless only
  where it is part of a Markdown or HTML link that leads to another file (a
  second `shot.png` in another note's `assets/`). A name counts in its other
  spellings too: percent-encoded in part, with Markdown backslashes (`a\(1\).png`),
  as HTML entities (`a&amp;b.png`, `gr&uuml;n.png`), with JSON escapes
  (`gr\u00fcn.png`, `assets\u002Fshot.png`), with the accents composed or
  decomposed, and without its extension in LaTeX sources and behind
  `\includegraphics` in any file (`\includegraphics{shot}`);
- a search was cut short (timeout, `refs.scan.max_files` without ripgrep,
  cancelled), met a file or a folder it could not read, or a reference provider
  failed;
- there is no project around the document (`no project found, searched only in
  <folder>`);
- the asset really lies outside the folder that is searched: a document from
  elsewhere with `refs.scan.root = "cwd"`, or a symlink or junction leading out
  of the project (also an assets folder shared between projects);
- a symlink or junction on the way leads out of the assets folder.

The search opens every file of the project, so it takes a while in a large one
(about 5 s on 12,500 files). Its two ripgrep searches get at least 30 s, more if
`refs.scan.timeout_ms` says so, and after a second a message says that the check
is still running. Running out of time still keeps every asset.

The reference providers do not read `build/`, `dist/`, `target/` and `vendor/`;
when assets are offered, a message names those folders the project has. (The
search for the file name does read one that git does not ignore.)

**The check before the trash** says in its question what the search left out:
those folders, no project (`no project found, searched only in <folder>`), or a
search that did not finish. The counts then read "at least".

What is searched, here, by the check before the trash and by `refs unused`, is the widest project around the
file (the packages on the way down to it too): the topmost folder above it that holds a root marker of `project_root`,
or a git repository. The home folder, what is above it and drive roots do not
count. `refs.scan.root = "cwd"` searches the cwd as configured. In a slow folder nothing is judged
before the project root is known; a folder that never answers leaves every asset
where it is. With no such folder at all there is no project, and no asset is
offered. A document that is itself a symlink takes no asset along: only the
link goes.

Right before each asset goes it is compared with what was checked (`lstat`:
type, file identity, size, times; and where the path leads). One that was
rewritten or swapped while the question was open is left in place and named.
A document that cannot be read offers no asset and says so.

**Picking the assets one by one.** **Inspect first** in the delete dialog shows
them as a checklist, after the reference picker where there are incoming
references:

```
Trash Test.md: 2 assets
  [x] assets/a.png
  [x] assets/b.png
   -  assets/c.png   kept: referenced by other.md
   -  assets/d.png   kept: unsure, the reference search could not look everywhere: …
  ----
  Trash file + 2 asset(s)
  Back
```

`<CR>` (or a double click on the row) ticks or unticks an asset and takes the action of the
two last rows; `j`/`k` move. A kept asset is only shown: the cursor passes over
it. With nothing ticked the row reads **Trash file only**. **Back**, `<Esc>` and
`q` lead back to the delete dialog with nothing deleted; closing the window, or
leaving it for another one, cancels the delete. The list takes no key for half a
second after it opens, so that typing ahead does not answer it, and it is laid
out again when the editor is resized. With `mode = "permanent"` the row reads
**Delete file + n asset(s) permanently**, and `delete` has to be typed before
they go; with nothing ticked it reads **Delete file only, permanently** and needs
no word. A list longer than the window says in its footer how many ticked assets
have not been on the screen yet (`12 more below`, `3 more above`) until each
has; nothing is locked, and the last row counts them all. A ticked asset is compared with what was checked once more right before
it goes. `on_delete = "auto"` shows no list.

What nobody looks at cannot keep an asset: files outside the repository,
linked folders and files ripgrep does not follow, installed packages and caches
(`node_modules`, `.venv`, `__pycache__`, `.cache`, `.next`), coding agents'
checkouts under `.claude/worktrees`, ignored files that are no Markdown,
binary documents (`.docx`, `.pdf`), names written without their extension
outside LaTeX or put together by code, named entities beyond the Latin-1 letters
and `&amp;` `&quot;` `&apos;` `&lt;` `&gt;` (`&ndash;`), a name with letters or
digits of it percent-encoded, and in LaTeX a stem with no ASCII letter or digit
used by anything but `\includegraphics`. Check the list in the dialog; an asset
sent to the trash comes back with `U`, in one step with the document.

**Off by default** (`refs.outgoing_assets.enabled = false`), independently
of the main `on_delete` switch above — a user may want incoming REF!
markers without cascade-delete-assets, or vice versa. It is opt-in until
this has real mileage: unlike the incoming-refs direction, which only ever
*marks* a link, this one *deletes files*, and doing that automatically by
default the first time someone upgrades is the wrong default to risk.
Wired into `d`/trash's confirm dialog regardless of the flag, but a no-op
while off — turning it on needs nothing beyond the config below.

### Rewriting a moved file's own outgoing links

Everything above fixes what *other* files say about the one that moved.
This is the other direction: a moved/renamed/copied file's **own** content
can itself hold links that were written for its old location — a note at
`Research/Research.md` linking to `../assets/Screenshot.png` reads a
directory too high once the note is moved up a level. `refs.outgoing_links`
rewrites those, the moment the file's own move lands.

It handles every style a link can be written in: relative (`../assets/x`,
re-derived for the new depth, not just kept as-is), absolute (left alone —
it already doesn't depend on where the file itself lives), and
`$VAR/…`-rooted (also `${VAR}/…` and `%VAR%/…`), when the variable is listed
in `outgoing_links.env_vars` or is a root of
[lib.nvim's named-roots registry](https://github.com/WKDSteve/lib.nvim/blob/main/lua/lib/nvim/fs/roots/README.md)
(`$REPOS_DIR` by default; `$NVIM_CONFIG_DIR` is always recognized, backed by
`stdpath("config")`, no config needed). The rewritten link keeps the `$VAR`
form under the deepest root that contains the new location, in the spelling
the link was written in (`${VAR}/…` and `%VAR%/…` stay so, and so does the
case of the name on Windows), and becomes absolute when none does. Moving a whole directory covers every file underneath it,
not just the one under the cursor, and a link whose *target* was moved in
the same batch (a folder containing both a note and the asset it points at)
is re-anchored to that target's own new location too.

In the common case both directions share one effective mode (an unset
`outgoing_links.mode` inherits `on_move`/`on_rename` for the operation), so
a move that touches both an incoming reference elsewhere and the moved
file's own outgoing link surfaces **one** chooser and reverts as **one**
`:Filetree refs undo` — not two separate prompts for what is, from the
user's side, a single move. Setting `outgoing_links.mode` explicitly to
diverge from `on_move`/`on_rename` costs a second, independent
confirmation/undo entry.

Copying is wired the same way, separately from the main `refs.copy` switch
above (which only ever gates the *incoming*-ref scan, and stays off by
default since a copy leaves the original in place): the pasted copy's own
outgoing links get the same treatment, while the original file — never
touched by a copy — is guaranteed untouched by this either.

**Off by default** (`refs.outgoing_links.enabled = false`), same opt-in
posture as cascade-delete-assets above. It covers markdown links and, with
`providers.python` (on) or `providers.ts_js` on, the relative imports of a moved script or of every
script in a moved folder: `./y` becomes `../src/y` (in Python `from .y` becomes
`from ..y`, or the absolute name when no package holds both), imports between the files
of the folder stay, and an import that already fits the new place is left
alone (also when a language server took care of the move, see
`refs.prefer_lsp`). `[[wiki]]`-style links are
not rewritten by it even with `wiki_links = true` — no wikilink-specific
retarget logic exists yet, so a `[[wiki]]` outgoing link is left as-is
rather than risk a wrong rewrite.

### Languages

| Provider | Covers | Default |
|---|---|---|
| `markdown` | `[text](./path)`, `![img](…)`, reference definitions `[id]: …`, HTML `src=`/`href=`, optionally `[[wiki]]` links | on |
| `lua` | `require("a.b")` / `require "a.b"`, including the submodule cascade when a directory moves | on |
| `python` | `import a.b`, `from a.b import x`, relative `from .x import y`, and a module named behind `import` (`from . import mod`, also in a list over several lines), and after `import a.b` the uses `a.b.f()` in that file; absolute names start at the project, or at a `src/` or `pyproject.toml` below it | on |
| `ts_js` | `import`/`export … from`, dynamic `import()`, CJS `require()`, `jest.mock()`/`vi.mock()`, `new URL(…, import.meta.url)`, relative specifiers plus `tsconfig`/`jsconfig` `paths` aliases | **off** |
| `c` | `#include "x.h"` and `<x.h>` of C and C++: from the folder of the file, the project, the folders above the file, and folders named `include`, `inc`, `src`, `source` or `lib`. Two of them with such a header: the line stays | on |
| `go` | import paths of a moved package folder, by the module path in `go.mod` | on |
| `plaintext` | a bare filesystem path written as running text — `see ../Test/Tester.md for the format` in prose, or the same in a code comment — with no link/require/import syntax around it | **off** (experimental) |

`ts_js` is opt-in: `tsserver` implements `willRenameFiles` and does a
better job when it is running, so the textual provider is there for
projects without it. The imports *inside* a moved script need
`outgoing_links.enabled` as well, see above.

`plaintext` is opt-in **and experimental** (`refs.experimental.plaintext`,
so it is clear it is new and its config shape may still move). A bare token
has a wider false-positive surface than a bracketed link, so the resolver is
the only thing between "looks like a path" and "gets rewritten": a token is
touched **only when it resolves to exactly the file that moved**, the same
test the markdown provider applies. It scans prose/text files in full
(`.md`, `.txt`, `.rst`, `.org`, `.adoc`, …) and — unless
`experimental.plaintext.comments = false` — the comment lines of source
files (`.lua`, `.py`, `.js`, `.ts`, …); a path in a string literal on a real
code line is left to that language's own provider. It never touches a token
already inside link/`src=`/`href=`/`[id]:`/`[[wiki]]` syntax (the markdown
provider owns those) or an external URL. gopath.nvim resolves the same
kind of bare path *under the cursor* for navigation — this is the write
side of the same idea, applied after a move.

A markdown file can link to *any* file type, so the markdown provider
runs for every move — renaming `foo.lua` fixes the docs that link to it,
not just the modules that require it.

References are matched by **resolving** each target against the file it
appears in and comparing absolute paths — never by comparing text. That
is what makes `../Test.md` from a subdirectory a match while a same-named
file in a different directory is not.

### Configuration

One central `refs` block, not per feature:

```lua
require("filetree").setup({
  refs = {
    enabled   = true,
    providers = { markdown = true, lua = true, python = true, ts_js = false, c = true, go = true },
    on_rename = "ask",    -- "ask" | "auto" | "off"
    on_move   = "ask",
    on_delete = "ask",
    copy      = false,    -- a copy leaves the original in place: nothing breaks
    picker    = "auto",   -- "auto" (the engine of pickers.nvim, else telescope, fzf-lua, quickfix) | "telescope" | "fzf-lua" | "quickfix"
    prefer_lsp = true,    -- don't re-do what a language server already rewrote
    wiki_links = false,   -- also scan [[wiki]]-style links
    experimental = {
      -- Rewrite bare paths written as running text / code comments, not just
      -- paths inside link/require/import syntax. Opt-in; shape may change.
      plaintext = {
        enabled  = false,
        comments = true,   -- also scan comment lines in source files
        -- extensions         = { … }  -- override the prose/text file list
        -- comment_extensions = { … }  -- override the source-file list
      },
    },
    -- Cascade-delete-assets: opt-in, independent of `on_delete` above.
    outgoing_assets = {
      enabled    = false,
      on_delete  = "ask",  -- "ask" | "auto" | "off"
      -- roots      = { "assets" }  -- override the default asset-folder name(s)
      -- extensions = { "png", … }  -- override the default extension allowlist
    },
    -- Rewrite a moved/renamed/copied file's OWN outgoing links (markdown,
    -- and the relative imports of Python, and of a script with `ts_js` on). Opt-in,
    -- independent of everything above.
    outgoing_links = {
      enabled  = false,
      -- mode     = "ask",  -- "ask" | "auto" | "off"; unset inherits on_move/on_rename
      env_vars = {},  -- e.g. { "REPOS_DIR" } -- names without the leading "$"
    },
    scan = {
      root              = "project",  -- "project" (nearest root) | "cwd"
      respect_gitignore = true,
      -- ignore         = { "vendor/", "*.min.js" },  -- files no reference is rewritten in
      max_files         = 5000,       -- cap for the ripgrep-free fallback walk
      timeout_ms        = 3000,
    },
    undo = true,
  },
})
```

The scan uses **ripgrep** as a pre-filter when it is installed (only files
that mention the name at all are read). Without ripgrep it falls back to a
capped libuv walk, which is slower but still correct. A ripgrep run that is out
of time (`refs.scan.timeout_ms`; a count and the asset searches get longer) is
not followed by that walk, which lists the tree synchronously and would block
the editor: the search is reported as incomplete, with what ripgrep had found by
then. Nothing is offered for deletion then. A rename or move whose search was
aborted or could not read everything asks before it rewrites what was found,
under `"auto"` too: the question says that links may be missing, and Cancel is
the default. The links that were not found keep the old name; raise the limit if
that happens. Over ~20 extension-
matching files that walk reads them in chunks across event-loop ticks with a
`[filetree.refs]` progress indicator instead of freezing the editor for the
whole scan.

The per-feature options this replaces — `check_markdown_refs`,
`refs_picker_prefer`, `smart_rename.update_references` — are migrated
automatically, with a one-time notice telling you what moved where.

### Adding a language

Providers are pluggable; a third-party one registers the same way the
built-ins do:

```lua
require("filetree.refs").register({
  name = "rust",
  plan = function(old_path, ctx)
    -- return nil when this provider has nothing to do for old_path
    return {
      needles    = { "…" },   -- fixed strings for the ripgrep pre-filter
      extensions = { "rs" },  -- which files may hold such a reference
      extract    = function(file, lineno, text) return { --[[ FiletreeRef… ]] } end,
      retarget   = function(ref, new_path) return "…" end,
    }
  end,
})
```

`refs.scan.ignore` names files that stay as they are: a pattern without a `/`
counts at any depth, one with a `/` from the project root, and a folder stands
for everything below it. A delete names them when they refer to the file, and
what offers something for deletion (`refs unused`, the assets of a deleted
document) counts the links in them.

Something was moved in a shell or with `git mv`:
`:Filetree refs moved <old> <new>` updates its references afterwards, with the
same question as a move in the tree.

See `lua/filetree/@types/refs.lua` for the full contract and
`lua/filetree/refs/providers/` for four worked examples.

- **Module:** `lua/filetree/refs/`
- **Commands:** `:Filetree refs undo`, `:Filetree refs status`,
  `:Filetree refs moved <old> <new>`,
  `:Filetree references` (`refs list`), `:Filetree refs unused`

## Open Replace

Opens the node under the cursor into an existing editor window — never
into the tree's own — in two shapes that differ in what becomes of the
buffer already sitting there.

`O` **replaces**: `:edit` over the editor window. The previous buffer
stays in the buffer list, it just isn't on screen any more.

`<C-M-CR>` **swaps**: the previous buffer is closed as well,
and the new file takes over the slot it held in the bufferline. Reach for
it when the buffer list is a working set rather than a history — opening
five files to find the one you wanted otherwise leaves four behind to
close by hand.

A swap refuses to run when the focused buffer has unsaved changes: it
says so and does nothing at all, rather than opening the file and quietly
leaving the old buffer behind (which would just be `O`). Write it first,
or use `O`.

**Keeping the slot** needs a buffer list that has slots. Neovim's own
order is the buffer numbers, and those only ever increase — a file opened
now can never sort ahead of one opened earlier, and no API moves it,
because there is nothing to move: the order isn't stored, it's derived.
Tabline plugins in the NvChad lineage keep `vim.t.bufs`, a per-tabpage
list they order themselves, and that one *can* be rewritten — so the new
buffer is put back at the index the replaced one held. Without such a
list the swap still swaps; the new file simply lands where its buffer
number puts it, which is last. Nothing errors, and there is nothing to
configure for it — the list is either there or it isn't.

`keymap_swap_alt` (default off) binds a second swap key, for terminals that
do not deliver Ctrl+Alt+Enter. **Breaking change (2026-11-05):** the swap used
to be `<M-CR>` (plain Alt+Enter is fullscreen in many terminals) with `<C-CR>`
as the second key; `<C-CR>` now belongs to `close_on_open` (open and keep the
tree open).

```lua
open_replace = {
  keymap          = "O",        -- replace; previous buffer stays listed
  keymap_swap     = "<C-M-CR>", -- swap; previous buffer closed
  keymap_swap_alt = false,      -- optional second swap key
  close_tree      = true,       -- close the tree after `keymap`
  swap_close_tree = false,      -- ... and after a swap
  keep_position   = true,       -- new buffer takes the replaced one's slot
},
```

- **Module:** `lua/filetree/features/fileops/open_replace/`
- **Keymaps:** `O`, `<C-M-CR>`

## Open Variants

Open a node in a vsplit (`sg`), split (`sv`), tab (`st`), or add it to
the buffer list without switching focus (`gb`/`<S-CR>`) — every common
"open, but not by replacing my current window" shape in one feature.

On a **directory**, `<S-CR>` does something else entirely: it collapses the
node via `adapter.collapse_node()`, a way back where the tree's own `<CR>`
does not close it again (neo-tree, see the note below). `gb` stays
file-only; only `<S-CR>` picks up the directory case.

- **Module:** `lua/filetree/features/fileops/open_variants/`
- **Keymaps:** `sg`, `sv`, `st`, `gb`/`<S-CR>`

### Collapsing a drilled-into directory (neo-tree)

neo-tree's `filesystem.group_empty_dirs` merges a chain of directories that
hold nothing but another single directory into one display line —
`personal` containing only `All` containing only `Finish` renders as
`personal/All/Finish`. Each `<CR>` lazily loads one more level and rebuilds
that merged node from scratch, which can leave it reporting
`is_expanded() == false` right after the very expand that just opened it —
so `<CR>` never recognizes it as open, and every further press just drills
one level deeper with no way back to `personal`.

`<S-CR>` collapses the node when it is expanded, and falls back to its
nearest collapsible ancestor when it isn't (the same fallback neo-tree's own
`close_node` command — bound to `C` by default — uses). Each merge step
re-parents the replacement node onto the *grandparent* of whatever it just
absorbed, so a chain merged all the way from a top-level directory ends up
parented directly on the tree root — nothing left to structurally collapse
without hiding the whole tree. For that case `<S-CR>` falls back once more,
to a plain refresh: a re-scan rebuilds the top level fresh from disk, which
is unmerged and collapsed because the node was never actually marked
expanded to begin with.

- **Module (adapter side):** `M.collapse_node()` in
  `lua/filetree/adapter/neotree.lua`

## Buffer Save

Force-save the adjacent editor's buffer (`<C-s>`) or the node's own
buffer if it's open elsewhere (`<M-s>`), without leaving the tree window.

- **Module:** `lua/filetree/features/fileops/buffer_save/`
- **Keymaps:** `<C-s>`, `<M-s>`

## Link Create

`:Filetree symlink` creates a symlink or hardlink inside the current tree
directory, pointing at a path you type into a prompt. The link is named
after the target's basename, and lands in the node under the cursor — its
own directory if it is one, otherwise its parent, the same resolution
Smart Create uses.

A directory target only ever gets a symlink: neither Windows nor POSIX
lets an unprivileged process hard-link a directory. A file target is
offered the Symlink / Hardlink choice.

`:Filetree symlink mark [path]` / `:Filetree symlink paste` are a faster
mark-once, paste-many pair for the same job. Marking with no path uses the
node under the cursor when the tree is focused, else the focused editor
buffer's file; an explicit path (relative or absolute) always wins.
Pasting inserts the marked source into the node under the cursor and picks
the link kind itself instead of asking: directories always get a symlink;
files get a hardlink on Windows (needs no elevation or Developer Mode,
unlike a Windows symlink) and a symlink elsewhere. Marking again replaces
the previous source; pasting does not clear it, so one marked source can
be linked into several places in a row.

**Env roots and portable links.** The target may be written with a root —
`$REPOS_DIR/x`, `$NVIM_CONFIG_DIR/x` (no environment variable needed for that
one) or a root of your own (see [Env roots](../configuration.md#env-roots)) —
and the messages show targets in that form. What the link itself *stores* is
decided by `features.link_create.relative`:

- `"auto"` (default): when the link and its target live under the **same**
  root, the target is stored **relative** (`../../proj/dir_a`). Such a link
  keeps working on another machine where that root is on another drive or
  under another home — an absolute `E:/repos/…` would not. "The same root"
  counts filetree's own `env_roots` roots only (`vars`, `extra`,
  `$NVIM_CONFIG_DIR`): a folder that another plugin or your registry config
  registers inside `$REPOS_DIR` does not split it, so a link between two
  `$REPOS_DIR` paths stays relative. (On Windows the
  relative text is written with backslashes: Windows does not resolve a
  relative symlink target written with `/`.)
  The created link is checked: a relative target is resolved against the
  link's *physical* directory, so a link inside a symlinked folder would
  dangle — such a link is stored absolute instead.
- Across two roots (link under `$REPOS_DIR`, target under
  `$NVIM_CONFIG_DIR`) there is no portable form: a symlink cannot carry an
  environment variable, and the two roots have no fixed layout between them.
  The target stays absolute and the message says so — see `repair` below for
  getting it back on another machine.
- `"always"`: relative whenever a relative form exists (same drive).
  `"never"`: always absolute. Hardlinks are never relative. With
  `env_roots = { enable = false }`, `"auto"` stores absolute targets.

Usercmd-first, like Path Copy's format picker: no key is bound by
default, so set `features.link_create.keymap` (or `.keymap_mark` /
`.keymap_paste`) if you want one.

A link created this way is not just another entry in the listing — see
[Link Marker](UI.md#link-marker) for the `⇢` sign that sets it apart in the
tree, and Node Info's `I` window for the `Link to:` / hard-link detail.

`:Filetree symlink check [path]` reports whether the node under the cursor
(or an explicit path, or the focused editor buffer's file) is a symlink at
all, and if so whether it still resolves — `:Filetree symlink checkall` runs
the same check over every marked node (else the node under the cursor),
skipping non-symlinks and summarizing the result.

`:Filetree symlink repair [path]` targets a broken symlink: it reads the
link's own recorded target and searches the filesystem for a file with a
matching name via [gopath.nvim](https://github.com/WKDSteve/gopath.nvim)
— an **optional** soft dependency, same style as PDF Open's pdfport.nvim
bridge. Found candidates are offered in a picker (plus "delete instead" /
"keep broken", which is focused; right after it opens it ignores the keys that
move and pick, they were meant for the tree); with gopath.nvim not installed, or nothing found, it falls
back to the delete-or-keep choice directly. `:Filetree symlink repairall`
runs this over every broken symlink among the marked nodes (else the node
under the cursor), one at a time.

Before any search, `repair` tries the cheapest candidate first: **the same
path under this machine's roots**. A link recorded on another machine as
`E:/repos/some-plugin.nvim/x.md` is re-anchored by its root's folder name —
everything after a `repos` segment is looked up under *this* machine's
`$REPOS_DIR` (likewise `nvim` for `$NVIM_CONFIG_DIR`, or the folder name of a
root of your own). This is what makes a cross-root link — which has to be
stored absolute — usable on a second device: `:Filetree symlink repairall` on
the marked links and pick the candidate. When it finds one the disk search is
skipped. (Switched off with the rest of `env_roots` by `enable = false`.)

The search never widens into Neovim's own cache/data/state directories
(that's where the undo/swap/shada directories live — a stray file there
could otherwise spuriously match a broken link's basename and get offered
as a bogus "candidate"), no matter what the two settings below are set to.

It runs in two passes, cheapest first: gopath's own cache and fast default
roots (buffer dir/cwd/git root) first, then — only if that comes up empty —
`features.link_create.repair_roots` (default `{ "$REPOS_DIR" }`,
`$VAR`-expanded) and `.repair_nvim_config_root` (default `true`, also
searches `stdpath("config")`), for a target that moved to a sibling project
entirely outside gopath's own search. Measured at ~0.1s even against a
5.8k-file/737MB directory, so both are on by default; if that second pass
is ever genuinely slow on a particular machine (e.g. a network drive),
`repair_search_slow_hint_ms` (default `2000`) notifies with a one-time hint
on how to narrow or disable it, and `repair_search_progress` (default
`"auto"`) shows a progress indicator for it — `"statusline"` feeds
`ui.nvim`'s statusline segment, `false` shows nothing. Neither pass blocks
the tree or any other window.

`:Filetree symlink delete` removes every symlink among the marked nodes
(else the node under the cursor) through the trash feature — a non-symlink
caught up in the same batch is skipped, never deleted. Trashing a symlink
(via `d`, or this command) only ever removes the link itself; the confirm
prompt says so explicitly rather than reading like an ordinary file delete.

- **Module:** `lua/filetree/features/fileops/link_create/`
- **Commands:** `:Filetree symlink`, `:Filetree symlink mark [path]`, `:Filetree symlink paste`, `:Filetree symlink check [path]`, `:Filetree symlink checkall`, `:Filetree symlink repair [path]`, `:Filetree symlink repairall`, `:Filetree symlink delete`
- **Config:** `features.link_create.keymap` / `.keymap_mark` / `.keymap_paste` (all unset by default), `.relative` (default `"auto"`), `.repair_roots` (default `{ "$REPOS_DIR" }`), `.repair_nvim_config_root` (default `true`), `.repair_search_progress` (default `"auto"`), `.repair_search_slow_hint_ms` (default `2000`)
