---@diagnostic disable: need-check-nil, undefined-field
-- top_level_autocmds_spec.lua -- `autocmds = { <feature> = false }` leaves the feature on and switches its
-- autocommands off, on the own tree and on the neo-tree adapter (stand-in, see top_level_fixture.lua).
-- `features.<name>.autocmds_enabled` wins over it, unknown names are reported once, a second setup() counts.
--
-- Usage: nvim --clean --headless -u NONE -l TESTS/top_level_autocmds_spec.lua

local here = vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, "S").source:sub(2)))
local F = dofile(here .. "/top_level_fixture.lua")
local t = F.t

local FEATURES = require("filetree.features").FEATURES

-- What stays with the switch off: cleaning up behind a feature's own window or highlight, not something
-- it does by itself.
local STAYS = {
  current_hl = { ColorScheme = true },
  breadcrumbs = { WinClosed = true },
  preview = { BufLeave = true, WinLeave = true }, -- ends the buffer preview and the focused float
  ignore_list = { VimEnter = true }, -- setup() waiting for neo-tree's own
}

-- every feature with autocommands of its own, written out: a new one belongs here and in the registry
local switchable = {
  "auto_reveal",
  "auto_resize",
  "breadcrumbs",
  "broken_link_notify",
  "close_on_open",
  "copy_move",
  "current_hl",
  "cursor_hide",
  "cwd_mode",
  "cwd_sync",
  "file_watcher",
  "git_status",
  "ignore_list",
  "kit_slot",
  "layout_guard",
  "link_marker",
  "lsp_diagnostics",
  "marks",
  "no_name_guard",
  "opened_sync",
  "preview",
  "session",
  "sidebar_guard",
  "size_info",
  "window_style",
}
local names, flagged = {}, {}
for name, info in pairs(FEATURES) do
  names[#names + 1] = name
  if info.autocmds then flagged[#flagged + 1] = name end
end
table.sort(flagged)
table.sort(switchable)
t.eq("the registry marks exactly these", flagged, switchable)

---The autocommands each feature has right now: feature -> set of "event".
local function live()
  local out = {}
  local function add(name, event)
    out[name] = out[name] or {}
    out[name][event] = true
  end
  -- asked from Neovim, not from lib.nvim's records: an autocommand deleted by group id stays listed there
  for _, autocmd in ipairs(vim.api.nvim_get_autocmds({})) do
    local group = tostring(autocmd.group_name)
    local name = group:match("^filetree_(.+)$")
    if name and FEATURES[name] then add(name, autocmd.event) end
  end
  return out
end

---Which feature a bufevents handler belongs to is in `bufevents.register`'s first argument.
local registered = {}
local bufevents = require("filetree.util.bufevents")
local register, unregister = bufevents.register, bufevents.unregister
bufevents.register = function(name, ...)
  registered[name] = true
  return register(name, ...)
end
bufevents.unregister = function(name)
  registered[name] = nil
  return unregister(name)
end

local function on(name)
  local events = {}
  for event in pairs(live()[name] or {}) do
    if not (STAYS[name] and STAYS[name][event]) then events[#events + 1] = event end
  end
  if registered[name] then events[#events + 1] = "buffer events" end
  table.sort(events)
  return events
end

local function features(extra)
  local out = {}
  for _, name in ipairs(names) do
    out[name] = vim.tbl_extend("force", { enabled = true }, (extra or {})[name] or {})
  end
  out.breadcrumbs.mode = "float"
  out.preview.mode = "float"
  out.window_style.highlights_isolate = true
  return out
end

local off = { nonsense = false, quickpick = false }
for _, name in ipairs(switchable) do
  off[name] = false
end

for _, backend in ipairs({ "native", "neotree" }) do
  print(backend)
  F.setup({ adapter = backend, features = features() })
  local buf = F.tree(backend)
  local with = {}
  for _, name in ipairs(switchable) do
    with[name] = #on(name) > 0
  end
  t.check("the switch is on: auto_reveal follows the buffers", with.auto_reveal)
  t.check("the switch is on: session saves on leaving", with.session)

  F.setup({ adapter = backend, features = features(), autocmds = off })
  local left = {}
  for _, name in ipairs(switchable) do
    if #on(name) > 0 then left[name] = on(name) end
  end
  t.eq("switched off: no autocommand is left", left, {})
  t.check(
    "switched off: the features still run",
    F.filetree.feature("auto_reveal") and F.filetree.feature("session")
  )
  t.check("switched off: their keys stay", F.has(buf, "gy", "clipboard"))

  F.setup({
    adapter = backend,
    features = features({ auto_reveal = { autocmds_enabled = true } }),
    autocmds = off,
  })
  t.check("the feature's own field wins", #on("auto_reveal") > 0)
  t.eq("... and the others stay off", on("current_hl"), {})

  -- without an entry under `features` at all (the usual config)
  F.setup({ adapter = backend, autocmds = { auto_reveal = false } })
  t.eq("no features table: auto_reveal is off", on("auto_reveal"), {})
  t.check("no features table: marks still redraws", #on("marks") > 0)

  F.setup({ adapter = backend })
  t.check("a setup() without the table: on again", #on("auto_reveal") > 0)

  if backend == "native" then F.filetree.adapter().close() end
  vim.cmd("silent! only")
end

local messages = {}
for _, said in ipairs(t.said) do
  if said:find("ignored --", 1, true) then messages[#messages + 1] = said end
end
t.eq("unknown names: one message for the session", #messages, 1)
t.check(
  "unknown names: all of them in it",
  messages[1] ~= nil and messages[1]:find("'nonsense', 'quickpick'", 1, true) ~= nil,
  messages[1]
)

t.finish("top_level_autocmds_spec")
