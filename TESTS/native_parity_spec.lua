-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields
-- TESTS/native_parity_spec.lua -- the neo-tree parity table (`filetree.native.neotree_parity`) stays
-- complete: every key bound on a real native tree has a row, every row's key is bound, every neo-tree
-- default mapping has a row, the doc lists every neo-tree key, and a "missing" row names a task.
--
--   nvim --clean --headless -u NONE -l TESTS/native_parity_spec.lua

-- never the Neovim folders of the person, also when started directly (TESTS/own_dirs.lua)
local own_dirs =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/own_dirs.lua")

local this = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(this, ":p:h:h")
vim.opt.rtp:prepend(root)
for _, dep in ipairs({ "lib.nvim", "ui.nvim" }) do
  for _, candidate in ipairs({
    vim.env[dep:upper():gsub("%.", "_") .. "_DIR"] or "",
    vim.fn.fnamemodify(root, ":h") .. "/" .. dep,
    root .. "/.deps/" .. dep,
    own_dirs.data .. "/lazy/" .. dep,
  }) do
    if candidate ~= "" and vim.fn.isdirectory(candidate .. "/lua") == 1 then
      vim.opt.rtp:prepend(candidate)
      break
    end
  end
end

local function say(text)
  io.stdout:write(text, "\n")
end
local passed, failed = 0, 0
local function eq(name, got, want)
  if vim.deep_equal(got, want) then
    passed = passed + 1
    say("  ok   " .. name)
  else
    failed = failed + 1
    say(("  FAIL %s  -- got %s want %s"):format(name, vim.inspect(got), vim.inspect(want)))
  end
end

vim.g.have_nerd_font = false
vim.g.mapleader = "\\"

local parity = require("filetree.native.neotree_parity")

-- ── the rows, pure ─────────────────────────────────────────────────────────────
local bad = {}
local neo_seen, dup = {}, {}
for i, row in ipairs(parity.rows) do
  local id = row.scope and (row.scope .. ":" .. tostring(row.neo)) or nil
  if row.status == "own" then
    if row.neo or not row.native then bad[#bad + 1] = i end
  else
    if not (row.neo and row.cmd and row.scope) then bad[#bad + 1] = i end
    if row.status == "missing" and not row.task then bad[#bad + 1] = i end
    if (row.status == "same" or row.status == "moved") and not row.native then bad[#bad + 1] = i end
    if id and neo_seen[id] then dup[#dup + 1] = id end
    if id then neo_seen[id] = true end
  end
end
eq("every row is well formed (a missing one names its task)", bad, {})
eq("no neo-tree key twice in one scope", dup, {})

local own_dup = {}
for _, row in ipairs(parity.rows) do
  if row.status == "own" then
    local n = 0
    for _, r in ipairs(parity.rows) do
      if r.native == row.native then n = n + 1 end
    end
    if n > 1 then own_dup[#own_dup + 1] = row.native end
  end
end
eq("an own key is not also named by a neo-tree row", own_dup, {})

-- ── against neo-tree's real defaults, when it is installed ─────────────────────
local defaults
for _, candidate in ipairs({
  vim.env.NEO_TREE_DIR or "",
  vim.fn.fnamemodify(root, ":h") .. "/neo-tree.nvim",
  own_dirs.data .. "/lazy/neo-tree.nvim",
}) do
  local file = candidate .. "/lua/neo-tree/defaults.lua"
  if candidate ~= "" and vim.uv.fs_stat(file) then
    local okd, d = pcall(dofile, file)
    if okd and type(d) == "table" then defaults = d end
    break
  end
end
if not defaults then
  say("n/a  neo-tree defaults not installed: the rows are not compared with them")
else
  local function keys_of(t)
    local out = {}
    for lhs, v in pairs(t or {}) do
      if type(lhs) == "string" and v ~= false then out[#out + 1] = lhs end
    end
    table.sort(out)
    return out
  end
  local function missing_rows(scope, t)
    local out = {}
    for _, lhs in ipairs(keys_of(t)) do
      if not neo_seen[scope .. ":" .. lhs] then out[#out + 1] = lhs end
    end
    return out
  end
  eq(
    "every neo-tree window mapping has a row",
    missing_rows("window", defaults.window.mappings),
    {}
  )
  eq(
    "every neo-tree filesystem mapping has a row",
    missing_rows("filesystem", defaults.filesystem.window.mappings),
    {}
  )
  local shared = {}
  for _, lhs in ipairs(keys_of(defaults.buffers.window.mappings)) do
    -- the buffers source shares most keys with the filesystem source: a row of either scope covers it
    if
      not (
        neo_seen["buffers:" .. lhs]
        or neo_seen["filesystem:" .. lhs]
        or neo_seen["window:" .. lhs]
      )
    then
      shared[#shared + 1] = lhs
    end
  end
  eq("every neo-tree buffers mapping has a row", shared, {})
end

-- ── against a real native tree ─────────────────────────────────────────────────
local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. "/lua", "p")
vim.fn.writefile({ "x" }, dir .. "/lua/a.lua")
vim.fn.writefile({ "x" }, dir .. "/README.md")
vim.cmd("cd " .. vim.fn.fnameescape(dir))
vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/README.md"))

local filetree = require("filetree")
filetree.setup({ adapter = "native", deps_popup = false, native = { watch = false } })
local adapter = filetree.adapter()
adapter.toggle_at("left", { dir = dir })
vim.wait(300, function()
  return false
end)
local buf = vim.api.nvim_win_get_buf(adapter.get_winid())

local bound = {}
for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
  local lhs = m.lhs:gsub("^\\", "<leader>"):gsub("^<Space>$", "<space>")
  bound[lhs] = true
end

local buffer_keys = parity.native_keys()
local unlisted, unbound = {}, {}
for lhs in pairs(bound) do
  if not buffer_keys[lhs] then unlisted[#unlisted + 1] = lhs end
end
for lhs in pairs(buffer_keys) do
  if not bound[lhs] then unbound[#unbound + 1] = lhs end
end
table.sort(unlisted)
table.sort(unbound)
eq("every key bound on the native tree has a row (add it to neotree_parity.lua)", unlisted, {})
eq("every row names a key that is bound on the native tree", unbound, {})

-- the builtin actions of the table are all reachable on a key the rows know
local view = require("filetree.native").current()
local unreached = {}
for _, a in ipairs(view.actions:list()) do
  if a.origin == "builtin" then
    local list = type(a.key) == "table" and a.key or { a.key }
    for _, key in ipairs(list) do
      if key and key ~= "" and not buffer_keys[key] then
        unreached[#unreached + 1] = a.name .. " " .. key
      end
    end
  end
end
eq("every builtin action's key has a row", unreached, {})

-- ── the doc lists every row ────────────────────────────────────────────────────
local doc = table.concat(vim.fn.readfile(root .. "/docs/native-neotree-parity.md"), "\n")
local undocumented = {}
for _, row in ipairs(parity.rows) do
  if row.neo and not doc:find("| `" .. row.neo .. "` |", 1, true) then
    undocumented[#undocumented + 1] = row.scope .. ":" .. row.neo
  end
end
eq("docs/native-neotree-parity.md has a line for every neo-tree key", undocumented, {})

say(("\n%d passed, %d failed"):format(passed, failed))
vim.cmd(failed == 0 and "qa!" or "cq")
