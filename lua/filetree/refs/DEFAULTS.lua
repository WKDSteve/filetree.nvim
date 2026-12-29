---@module 'filetree.refs.DEFAULTS'
--- Defaults for the reference engine.
---
--- Lives in its own file because two places need the exact same table and must
--- never drift apart: `filetree.config.DEFAULTS` (so `setup({ refs = … })` is
--- documented and deep-merged like every other option) and `filetree.refs`
--- itself (so the engine is usable — in a test, or before `setup()` ran — with
--- no configuration at all).

---@type FiletreeRefsConfig
return {
  enabled = true,

  -- Which languages take part. An unlisted provider (a third-party one
  -- registered via `refs.register`) counts as enabled; only an explicit
  -- `false` turns one off.
  providers = {
    markdown = true,
    lua = true,
    python = true,
    -- Opt-in: without a tsconfig `paths` map, alias-heavy projects get little
    -- out of it, and tsserver already handles renames via willRenameFiles.
    ts_js = false,
    c = true, -- `#include` of C and C++
    go = true,
  },

  -- What happens after a mutation found references:
  --   "ask"  → chooser (Update all / Select… / Show diff / Leave as-is)
  --   "auto" → update everything without asking
  --   "off"  → don't even scan
  on_rename = "ask",
  on_move = "ask",
  on_delete = "ask", -- trash: mark the now-dangling links as REF!
  copy = false, -- a copy leaves the original in place, so it breaks nothing

  -- Backend for the "Select…" multi-select picker.
  picker = "auto", -- "auto" | "telescope" | "fzf-lua" | "quickfix"; "auto": the engine of pickers.nvim first

  -- When an LSP client already applied a workspace edit for the rename, skip
  -- the textual code providers instead of editing the same lines twice.
  -- Markdown and Lua opt out of the skip (no server rewrites markdown links,
  -- and lua_ls never implements willRenameFiles).
  prefer_lsp = true,

  -- `[[wiki]]`-style links are not standard markdown, so they are only
  -- scanned when asked for.
  wiki_links = false,

  -- Cascade-delete-assets: when
  -- a file is deleted, detect links it holds to asset files (screenshots,
  -- etc.) under a configured root and offer to delete those too, once
  -- nothing else still references them. The mirror of the on_delete/for_delete
  -- pipeline above (which handles the OPPOSITE direction: who points AT the
  -- file being deleted), so it gets its own on/off and ask/auto switch rather
  -- than sharing `on_delete` — a user may want one direction without the
  -- other. Opt-in (`enabled = false`) until this has real mileage; wired into
  -- `d`/trash's confirm dialog regardless of this flag, but a no-op while off.
  outgoing_assets = {
    enabled = false,
    on_delete = "ask", -- "ask" | "auto" | "off" — "off" here also short-circuits `enabled`

    -- `roots`/`extensions` are deliberately left unset here, same reasoning
    -- as `experimental.plaintext` below: `vim.tbl_deep_extend` merges
    -- list-shaped tables by index, so a hardcoded default here would leave
    -- stray entries behind a shorter user-supplied list (e.g. narrowing
    -- `extensions` to `{"png"}` would silently keep every other default
    -- extension too). Left unset, `filetree.refs.assets` falls back to its
    -- own `DEFAULT_ROOTS`/`DEFAULT_EXTENSIONS` — tried first relative to the
    -- linking file's own directory, then the project root; extensions are an
    -- allowlist (image/video shapes), never a denylist, and deliberately
    -- exclude `pdf` (often a real document, not a disposable screenshot).
    -- roots      = { "assets" }
    -- extensions = { "png", "jpg", "jpeg", "gif", "svg", "webp", "bmp", "ico", "mp4", "mov" }

    -- No separate `providers` toggle here: only `markdown` links to assets,
    -- and the top-level `providers` table above already governs whether it
    -- takes part at all.
  },

  -- Rewrite the OUTGOING links found INSIDE a moved/renamed/copied file's own
  -- content, so they still resolve correctly from its new location (`../x.png`
  -- in a markdown file that just moved a directory level, `from .x` in
  -- Python, `./x` in a script when `providers.ts_js` is on). The mirror of the
  -- main incoming-refs pipeline above (which fixes OTHER files that point AT
  -- the moved file), hence its own on/off switch — a user may want one
  -- direction without the other, same reasoning as `outgoing_assets`. Opt-in
  -- until this has real mileage.
  outgoing_links = {
    enabled = false,

    -- Unset (the default) inherits on_move/on_rename for the op in question,
    -- so the common case (both directions should behave the same way) asks
    -- at most once per operation instead of twice. Set to "ask"|"auto"|"off"
    -- to diverge explicitly — that costs a second confirmation/undo entry
    -- when the two directions land on different effective modes.
    -- mode = "ask",

    -- Environment variable names (without the leading "$") recognized in a
    -- "$VAR/..." link target, e.g. { "REPOS_DIR" }. "$NVIM_CONFIG_DIR" is
    -- always recognized in addition (backed by vim.fn.stdpath("config"), not
    -- an actual environment variable), no config needed for it.
    env_vars = {},
  },

  -- In-development reference features. Each one is opt-in and its config
  -- shape may still change between releases — kept under `experimental` so
  -- that is unambiguous. Only scalars live here on purpose: the list-shaped
  -- options (`extensions`, `comment_extensions`) default to the provider's
  -- own built-in lists when left unset, because `vim.tbl_deep_extend` merges
  -- lists by index and would otherwise leave stray default entries behind a
  -- shorter user list.
  experimental = {
    -- Rewrite bare filesystem paths written as running text — `see
    -- ../Test/Tester.md for the format` in prose, or the same in a code
    -- comment — not just paths inside link/require/import syntax. A bare
    -- token has a wider false-positive surface, so a match is only rewritten
    -- when it *resolves to exactly the moved file*. See
    -- docs/FEATURES/FILEOPS.md#references.
    plaintext = {
      enabled = false,
      -- Also scan comment lines in source files (.lua/.py/.js/…), not only
      -- prose/text files. Set false to restrict to prose/text.
      comments = true,
      -- extensions          = { "md", "txt", … }  -- override prose list
      -- comment_extensions  = { "lua", "py", … }  -- override comment list
    },
  },

  scan = {
    root = "project", -- "project" (nearest root) | "cwd"
    respect_gitignore = true,
    -- Files that stay as they are: { "vendor/", "*.min.js", "docs/archive/" }. Unset here for the same
    -- reason as the lists above.
    -- ignore = {},
    max_files = 5000, -- cap for the fallback walk (no ripgrep, or a failed/timed-out run)
    timeout_ms = 3000,
  },

  -- On-demand reports over the reference engine: `:Filetree references` (who
  -- points at this file) and `:Filetree refs unused` (which files in a folder
  -- nobody points at). Read-only counterpart of the rewrite pipeline above,
  -- so they run whatever `enabled`/`on_*` say.
  report = {
    -- How `:Filetree references` shows the list: "popup" (a float, <CR> jumps)
    -- or "picker" (telescope / fzf-lua / quickfix, per `picker` above).
    view = "popup",
    -- `extensions` is left unset on purpose (list-shaped, see the note under
    -- `outgoing_assets`): `refs unused` then falls back to the asset
    -- allowlist of `filetree.refs.assets`; `--all` lifts the filter.
    -- extensions = { "png", "jpg", … }
    max_files = 5000, -- files one `refs unused` sweep checks at most
  },

  -- Keep the previous content of every rewritten line so `:Filetree refs undo`
  -- (and trash's `U`, which reverts the delete's own rewrite) can put it back.
  undo = true,
  -- How many rewrites stay undoable. The stack holds each touched line twice
  -- -- the content before the rewrite, to restore, and the content after it,
  -- to verify nothing has edited that line since -- and nothing else, so
  -- raising this is cheap.
  undo_depth = 10,
}
