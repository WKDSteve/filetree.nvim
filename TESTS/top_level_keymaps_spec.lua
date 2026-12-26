---@diagnostic disable: need-check-nil, undefined-field
-- top_level_keymaps_spec.lua -- the top-level `keymaps` table reaches the keys the features bind by default, on the
-- own tree and on the neo-tree adapter (stand-in, see top_level_fixture.lua). `features.<name>` wins over it, `false`
-- switches a key off, a key can be spelled any way, unknown names are reported once, a second setup() counts.
--
-- Usage: nvim --clean --headless -u NONE -l TESTS/top_level_keymaps_spec.lua

local here = vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, "S").source:sub(2)))
local F = dofile(here .. "/top_level_fixture.lua")
local t = F.t

-- what every feature binds, read off the one way they all bind (for the list check at the end)
local bind = require("filetree.util.bind")
local bound = {}
local function record(feature, cfg, specs)
  for _, spec in ipairs(specs) do
    local lhs = (spec.cfg or cfg)[spec.field]
    if lhs == nil then lhs = spec.default end
    if type(lhs) == "table" then lhs = lhs[1] end
    local name = feature:gsub("/global$", "")
    if type(lhs) == "string" and lhs ~= "" and spec.field ~= "_prefix" then
      bound[name] = bound[name] or {}
      bound[name][lhs] = true
    end
  end
end
for _, fn in ipairs({ "bind", "bind_buffer" }) do
  local real = bind[fn]
  bind[fn] = function(feature, cfg, specs, ...)
    record(feature, cfg, specs)
    return real(feature, cfg, specs, ...)
  end
end

local function unknown_messages()
  local out = {}
  for _, said in ipairs(t.said) do
    if said:find("ignored --", 1, true) then out[#out + 1] = said end
  end
  return out
end

local moved = {
  gs = "gS", -- live_search
  ["<Leader>mc"] = false, -- marks: clear, spelled with a capital
  ["<c-s>"] = "<C-y>", -- buffer_save, spelled small
  ["<CR>"] = "<C-j>", -- preview
  I = "gI", -- node_info, overruled below
  ZZZ = "a",
  nope = false,
}

for _, backend in ipairs({ "native", "neotree" }) do
  print(backend)
  local opts = {
    adapter = backend,
    keymaps = moved,
    features = { node_info = { keymap = "I" }, tree_toggle = { enabled = true } },
  }
  F.setup(vim.deepcopy(opts))
  local buf = F.tree(backend)

  t.check(
    "a default key moves",
    F.has(buf, "gS", "live search") and not F.has(buf, "gs", "live search"),
    F.desc(buf, "gs")
  )
  t.check(
    "false switches a key off",
    not F.has(buf, "<leader>mc", "clear all marks"),
    F.desc(buf, "<leader>mc")
  )
  t.check(
    "any spelling of a key counts",
    F.has(buf, "<C-y>", "save") and not F.has(buf, "<C-s>", "save"),
    F.desc(buf, "<C-y>")
  )
  t.check(
    "the feature's own field wins",
    F.has(buf, "I", "info") and not F.has(buf, "gI", "info"),
    F.desc(buf, "gI")
  )
  t.check(
    "the wrapped <CR> moves with the table",
    F.has(buf, "<C-j>", "adapter default"),
    F.desc(buf, "<C-j>")
  )
  t.eq(
    "the config carries the effective key",
    F.filetree.config().features.live_search.keymap,
    "gS"
  )

  -- the cheatsheet lists what is bound
  local sheet = F.filetree.feature("cheatsheet")
  vim.api.nvim_set_current_win(vim.fn.win_findbuf(buf)[1])
  sheet.show()
  local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  t.check(
    "the cheatsheet shows the moved key",
    text:find("gS%s+Live search") ~= nil,
    text:sub(1, 200)
  )
  vim.api.nvim_win_close(0, true)

  -- the menu's hints
  local hint
  for _, item in ipairs(require("filetree.integrations.menu").items()) do
    if item.name == "Node info" then hint = item.rtxt end
  end
  t.eq("the menu hint follows the feature's own field", hint, "I")

  t.check("a global key moves too", F.has(nil, "<M-c>", "toggle tree in this window"))

  -- a second setup() with other values, the tree still open
  F.setup(vim.tbl_extend("force", vim.deepcopy(opts), {
    keymaps = { gs = "gZ", ["<M-c>"] = "<M-x>" },
    features = { tree_toggle = { enabled = true } },
  }))
  t.check("second setup: the new key", F.has(buf, "gZ", "live search"), F.desc(buf, "gZ"))
  t.check(
    "second setup: the previous key is gone",
    not F.has(buf, "gS", "live search"),
    F.desc(buf, "gS")
  )
  t.check(
    "second setup: a key no longer switched off is back",
    F.has(buf, "<leader>mc", "clear all marks")
  )
  t.check(
    "second setup: <CR> is back",
    F.has(buf, "<CR>", "adapter default") and not F.has(buf, "<C-j>", "adapter default"),
    F.desc(buf, "<CR>")
  )
  t.check(
    "second setup: a global key moves",
    F.has(nil, "<M-x>", "toggle tree in this window")
      and not F.has(nil, "<M-c>", "toggle tree in this window")
  )

  F.setup({ adapter = backend })
  t.check(
    "no table: the defaults",
    F.has(buf, "gs", "live search") and not F.has(buf, "gZ", "live search"),
    F.desc(buf, "gs")
  )

  if backend == "native" then
    -- keys of the own tree itself stay what they were: a feature key that shared one leaves it behind
    F.setup({ keymaps = { ["-"] = "gu" } })
    t.check(
      "a moved feature key: the tree's own key stays",
      F.has(buf, "-", "parent") and F.has(buf, "gu", "up"),
      F.desc(buf, "-")
    )
    F.setup({ features = { preview = { enabled = false } } })
    t.check(
      "preview off again: <CR> is the tree's own",
      F.has(buf, "<CR>", "open") and not F.has(buf, "<CR>", "image"),
      F.desc(buf, "<CR>")
    )
    F.filetree.adapter().close()
  end
  vim.cmd("silent! only")
end

local said = unknown_messages()
t.eq("unknown names: one message for the session", #said, 1)
t.check(
  "unknown names: all of them in it",
  said[1] ~= nil
    and said[1]:find("'ZZZ'", 1, true) ~= nil
    and said[1]:find("'nope'", 1, true) ~= nil,
  said[1]
)
t.check(
  "unknown names: the known ones are not",
  said[1] ~= nil and not said[1]:find("'gs'", 1, true),
  said[1]
)

-- the table of the caller is not changed
local own = { gs = "" }
F.setup({ keymaps = own })
t.eq("setup() leaves the caller's table alone", own, { gs = "" })

-- the list the table is matched against is what the features bind
bound = {}
local all = {}
for name in pairs(require("filetree.features").FEATURES) do
  all[name] = { enabled = true }
end
-- both preview modes: they bind different keys
for _, mode in ipairs({ "buffer", "float" }) do
  all.preview.mode = mode
  F.setup({ features = all })
  F.tree("native")
  F.filetree.adapter().close()
end
local listed = require("filetree.config.keys")
local missing, stale = {}, {}
for feature, keys in pairs(bound) do
  local values = {}
  for _, lhs in pairs(listed[feature] or {}) do
    values[lhs] = true
  end
  for lhs in pairs(keys) do
    -- context_menu binds the repeats of a double click along with its key
    if not values[lhs] and not lhs:find("RightMouse", 1, true) then
      missing[#missing + 1] = feature .. " " .. lhs
    end
  end
end
for feature, fields in pairs(listed) do
  for _, lhs in pairs(fields) do
    if not (bound[feature] or {})[lhs] and not lhs:find("RightMouse", 1, true) then
      stale[#stale + 1] = feature .. " " .. lhs
    end
  end
end
table.sort(missing)
table.sort(stale)
t.eq("every bound default key is listed", missing, {})
t.eq("every listed key is bound", stale, {})

t.finish("top_level_keymaps_spec")
