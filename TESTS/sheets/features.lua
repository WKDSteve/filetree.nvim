-- TESTS/sheets/features.lua -- the functionalities of the own tree (`adapter = "native"`) as its reader meets them;
-- `testing sheets report` says which ones have a feature sheet (`feature = "<id>"`) and in which state, and K16 warns
-- about a sheet that names an id not listed here. Data: read with an empty environment like a sheet (testing.nvim
-- docs/SHEETS.md). The why of each one is in docs/FEATURES/BACKENDS.md.
return {
  {
    id = "filetree.native-sticky-parents",
    title = "While the tree is scrolled, the folders the top row lies in stay pinned on top",
    surface = { "config:native.sticky_parents" },
    docs = "docs/FEATURES/BACKENDS.md",
  },
  {
    id = "filetree.native-root-history",
    title = "<BS> and g<BS> go back and forward through the roots shown, E opens every folder below one up to a cap",
    surface = {
      "binding:<BS>",
      "binding:g<BS>",
      "binding:-",
      "binding:E",
      "config:native.expand_all_max",
    },
    docs = "docs/FEATURES/BACKENDS.md",
  },
  {
    id = "filetree.native-views",
    title = "The tree shows views (files, buffers, git ...) and a bar of them in its winbar",
    surface = {
      "config:native.views",
      "config:native.view_bar",
      'binding:"',
      "binding:!",
    },
    docs = "docs/FEATURES/BACKENDS.md",
  },
  {
    id = "filetree.native-current-marker",
    title = "The active buffer's row carries a marker one level in from its folder's arrow, or none",
    surface = { "config:features.current_hl.icon", "config:features.current_hl.icon_hl" },
    docs = "docs/FEATURES/UI.md",
  },
  {
    id = "filetree.native-ai",
    title = ":Filetree ask turns a sentence into actions of the tree, and asks before one that changes files",
    surface = { "command:Filetree ask", "config:native.ai" },
    docs = "docs/FEATURES/AI.md",
  },
  {
    id = "filetree.native-helper",
    title = "The helper process lists, sizes and watches for the tree, and the Lua tiers take over when it ends",
    surface = { "config:native.fs.helper" },
    docs = "docs/FEATURES/BACKENDS.md",
    -- the program is built by cargo or downloaded from a release (helper.yml); neither a sheet's
    -- sandbox nor ci.yml has it, and a feature sheet that skips without it is red on CI
    perf = "manual:needs the built filetree-helper program, which the sheets' sandbox and ci.yml do not have",
  },
  {
    id = "filetree.helper-build",
    title = ":Filetree helper build builds or downloads the helper program in the background, cancellable",
    surface = { "command:Filetree helper build", "command:Filetree helper cancel" },
    docs = "docs/FEATURES/BACKENDS.md",
  },
  {
    id = "filetree.system-open",
    title = "A node opens in the system's default application (<leader>sm, preview of system_exts, a PDF without pdfport)",
    surface = {
      "config:features.open_with.keymap",
      "config:features.preview.system_exts",
      "binding:<leader>sm",
    },
  },
  {
    id = "filetree.open-in-fm",
    title = "<leader>fm shows the node under the cursor in the file manager",
    surface = {
      "config:features.open_in_fm.command",
      "binding:<leader>fm",
    },
  },
  {
    id = "filetree.open-with",
    title = "A key of the user's list of applications opens the node under the cursor with that application",
    surface = { "config:features.open_with.apps" },
  },
  {
    id = "filetree.shell-run",
    title = "i runs a shell command in the folder of the node under the cursor, in a terminal split",
    surface = {
      "config:features.shell_run.keymap",
      "binding:i",
    },
  },
  {
    id = "filetree.compress",
    title = "gz compresses the node under the cursor (or the marked ones) to a zip beside it",
    surface = {
      "command:Filetree compress",
      "config:features.compress.keymap",
      "binding:gz",
      "command:Filetree compress each",
      "command:Filetree compress together",
    },
  },
  {
    id = "filetree.grep-in-dir",
    title = "gr searches the text below the folder under the cursor into the quickfix list (or a picker)",
    surface = {
      "command:FiletreeGrepInDir",
      "config:features.grep_in_dir.prefer",
      "binding:gr",
    },
  },
  {
    id = "filetree.git-status",
    title = "Each row of the tree carries the git state of its file as a sign, a folder the worst below it",
    surface = { "config:features.git_status.signs" },
  },
  {
    id = "filetree.native-git-view",
    title = "The view git of the own tree groups the changed files, ga stages and gu unstages the one under the cursor",
    surface = {
      "config:native.views",
      "binding:ga",
      "binding:gu",
    },
    docs = "docs/FEATURES/BACKENDS.md",
  },
  {
    id = "filetree.trash",
    title = "d moves the node under the cursor (or the marked ones, in one process) to the system trash, U brings the last one back",
    surface = {
      "config:features.trash.keymap",
      "config:features.trash.keymap_undo",
      "binding:d",
      "binding:U",
      "binding:<leader>th",
      "command:Filetree trash undo",
      "command:Filetree trash history",
      "command:Filetree trash dry-run",
      "command:Filetree safety list",
      "command:Filetree safety dry-run",
    },
  },
  {
    id = "filetree.size-info",
    title = "A column shows the size of each file, and of each folder once a process has added it up",
    surface = { "command:FiletreeSizeRefresh", "config:features.size_info.show_dirs" },
  },
  {
    id = "filetree.context-menu",
    title = "A right click on a node opens the context menu, a quick second one (a double click) too",
    surface = {
      "config:features.context_menu.keymap",
      "binding:<RightMouse>",
      "binding:<2-RightMouse>",
    },
    docs = "docs/FEATURES/UI.md",
  },
  {
    id = "filetree.files-create",
    title = "a creates a file or a folder below the node under the cursor, A one from a template",
    surface = {
      "binding:a",
      "binding:A",
      "command:Filetree create",
      "command:Filetree template",
    },
  },
  {
    id = "filetree.files-rename",
    title = "r renames the node under the cursor, <leader>rb the names of all shown nodes in a buffer",
    surface = {
      "binding:r",
      "binding:<leader>rb",
      "command:Filetree smartrename",
      "command:Filetree rename",
      "command:Filetree renamebatch dry-run",
    },
  },
  {
    id = "filetree.files-move-copy",
    title = "c, x and p copy and move nodes, M moves them to a typed folder, and a taken name is asked about",
    surface = {
      "binding:c",
      "binding:x",
      "binding:p",
      "binding:P",
      "binding:X",
      "binding:M",
      "command:Filetree move",
      "command:Filetree clipboard copy",
      "command:Filetree clipboard cut",
      "command:Filetree clipboard paste",
      "command:Filetree clipboard show",
      "command:Filetree clipboard clear",
      "command:Filetree copymove dry-run",
    },
  },
  {
    id = "filetree.files-save",
    title = "<C-s> and <M-s> save a file from the tree, dd in the buffers view deletes the buffer and not the file",
    surface = {
      "binding:<C-S>",
      "binding:<M-s>",
      "binding:dd",
    },
  },
  {
    id = "filetree.marks",
    title = "m marks nodes, one, a selection or all shown, and the marks can be jumped to, listed and cleared",
    surface = {
      "binding:m",
      "binding:m@x",
      "binding:[m@x",
      "binding:]m",
      "binding:[m",
      "binding:]M",
      "binding:[M",
      "binding:gm",
      "binding:<leader>mi",
      "binding:<leader>mc",
      "binding:<leader>ms",
      "command:Filetree marks all",
      "command:Filetree marks clear",
      "command:Filetree marks show",
    },
  },
  {
    id = "filetree.symlinks",
    title = ":Filetree symlink makes, checks, repairs and deletes symbolic links",
    surface = {
      "command:Filetree symlink",
      "command:Filetree symlink mark",
      "command:Filetree symlink paste",
      "command:Filetree symlink check",
      "command:Filetree symlink checkall",
      "command:Filetree symlink repair",
      "command:Filetree symlink repairall",
      "command:Filetree symlink delete",
    },
  },
  {
    id = "filetree.refs",
    title = "The references to a file are listed, rewritten when it is renamed, and files without any are found",
    surface = {
      "command:Filetree references",
      "command:Filetree refs list",
      "command:Filetree refs status",
      "command:Filetree refs undo",
      "command:Filetree refs unused",
      "command:Filetree mdrefs confirm",
      "command:Filetree mdrefs cancel",
    },
  },
}
