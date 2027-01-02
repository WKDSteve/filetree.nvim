---@module 'filetree.native.schema'
--- What the top-level option `native` may hold (`Filetree.Native.Opts`), in the forms of `lib.lua.config.schema`.
--- `filetree.config` checks the user's table against it in `setup()`: an unknown name is reported with a hint, a value
--- of the wrong type is reported and left out, so the default applies.
---
--- Data only: `setup()` reads it whichever adapter is used, and must not load the tree for that.
--- `TESTS/config_schema.lua` fails when it and the annotated options drift apart.

---@type table<string, Lib.Config.Schema.Spec>
return {
  position = {
    "string",
    enum = { "left", "right", "top", "bottom", "float", "current" },
  },
  width = { "number", min = 1 },
  height = { "number", min = 1 },
  hijack_netrw = "boolean",
  group_empty_dirs = "boolean",
  icons = "boolean",
  max_entries = { "number", min = 0 },
  watch = "boolean",
  search_max = { "number", min = 1 },
  view_bar = "boolean",
  name_float = "boolean",
  width_key = "string|false",
  expand_all_max = { "number", min = 0 },
  sticky_parents = { "number|false", min = 0 },
  fs = { "table", fields = { helper = "string|false" } },
  -- a view is a source name, or a list of them with a name, a title and an icon
  views = { "table", of = "string|table" },
  sparse_checkout = {
    "table",
    fields = {
      enabled = "boolean",
      icon = "string",
      key = "string|false",
      max_kb = { "number", min = 0 },
    },
  },
  ai = {
    "table",
    fields = {
      enabled = "boolean",
      provider = "string",
      model = "string",
      timeout_ms = { "number", min = 1 },
      max_paths = { "number", min = 0 },
      keys = { "table", fields = { ask = "string|false", listen = "string|false" } },
      button = "boolean",
      record = {
        "table",
        fields = {
          tool = { "string", enum = { "auto", "ffmpeg", "sox" } },
          device = "string",
          silence = { "number", min = 0 },
          max_seconds = { "number", min = 1 },
        },
      },
    },
  },
}
