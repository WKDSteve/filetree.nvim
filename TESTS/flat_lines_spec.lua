---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- flat_lines_spec.lua -- `get_node_at_line` of the adapters that list one folder at a time (netrw, oil, mini.files),
-- and what it switches on: the dimming of the filter, which has no native way there.
--
-- netrw is real. oil.nvim and mini.files are stand-ins with the documented functions the adapters call
-- (`get_entry_on_line`, `get_current_dir`; `get_fs_entry`), since neither is a dependency of the suite.
-- adapter_lines.lua holds the same assertions against a real neo-tree and nvim-tree.
--
-- Usage: nvim --clean --headless -u NONE -l TESTS/flat_lines_spec.lua   (exit 1 = a check failed)

local this = debug.getinfo(1, "S").source:sub(2)
local root_dir = vim.fn.fnamemodify(this, ":p:h:h")
vim.opt.rtp:prepend(root_dir)
for _, name in ipairs({ "ui.nvim", "lib.nvim" }) do
  local dir = vim.env[name:upper():gsub("[^%w]", "_") .. "_DIR"]
    or (vim.fn.fnamemodify(root_dir, ":h") .. "/" .. name)
  if vim.fn.isdirectory(dir) == 1 then vim.opt.rtp:prepend(dir) end
end

local failures = 0
local function check(name, cond, detail)
  if cond then
    print("PASS  " .. name)
  else
    failures = failures + 1
    print("FAIL  " .. name .. (detail and ("  -> " .. tostring(detail)) or ""))
  end
end

local function slash(p)
  return (tostring(p):gsub("\\", "/"))
end

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp .. "/src", "p")
tmp = slash(vim.uv.fs_realpath(tmp))
vim.fn.writefile({ "x" }, tmp .. "/alpha.lua")
vim.fn.writefile({ "x" }, tmp .. "/two  blanks.txt")
vim.fn.writefile({ "x" }, tmp .. "/zeta.lua")

local filter = require("filetree.features.search.filter")

---What must hold for any adapter: a line answers with the entry drawn on it, or nil.
---@param adapter table
---@param bufnr integer
---@param expected string[]  every entry, in any order
local function check_lines(adapter, bufnr, expected)
  local label = adapter.name .. ": "
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local names, bad = {}, {}
  for i = 0, #lines - 1 do
    local n = adapter.get_node_at_line(bufnr, i)
    if n then
      names[#names + 1] = n.name
      if not lines[i + 1]:find(n.name, 1, true) then bad[#bad + 1] = i .. " text" end
      if slash(n.path) ~= tmp .. "/" .. n.name then bad[#bad + 1] = i .. " path " .. n.path end
      if n.line_number ~= i + 1 then bad[#bad + 1] = i .. " line_number" end
      if adapter.get_node_line(n.path) ~= i + 1 then bad[#bad + 1] = i .. " get_node_line" end
      local want = n.name == "src" and "directory" or "file"
      if n.type ~= want then bad[#bad + 1] = i .. " type " .. n.type end
      local open = nil
      if want == "directory" then open = false end
      if n.is_expanded ~= open then bad[#bad + 1] = i .. " is_expanded" end
    end
  end
  table.sort(names)
  table.sort(expected)
  check(
    label .. "every entry is found, and nothing else",
    vim.deep_equal(names, expected),
    vim.inspect(names)
  )
  check(label .. "the entry is the one drawn there", #bad == 0, table.concat(bad, "; "))
  local other = vim.api.nvim_create_buf(false, true)
  check(label .. "another buffer answers nil", adapter.get_node_at_line(other, 0) == nil)
  check(label .. "a line past the end answers nil", adapter.get_node_at_line(bufnr, #lines) == nil)
  check(label .. "a line before the first answers nil", adapter.get_node_at_line(bufnr, -1) == nil)

  -- the filter, from a window that is not the tree: that is where its input has the focus
  filter.setup({ enabled = true, keymap = false, keymap_clear = false }, adapter)
  filter.apply("zeta")
  local ns = vim.api.nvim_get_namespaces().filetree_filter
  local dimmed = {}
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, {})) do
    dimmed[m[2]] = true
  end
  local wrong, seen = {}, 0
  for i = 0, #lines - 1 do
    local n = adapter.get_node_at_line(bufnr, i)
    if n then
      seen = seen + 1
      if (n.name == "zeta.lua") == (dimmed[i] == true) then wrong[#wrong + 1] = n.name end
    end
  end
  check(
    label .. "the filter dims exactly the entries that do not match",
    seen == #expected and #wrong == 0,
    table.concat(wrong, ", ")
  )
  filter.clear()
  check(
    label .. "clearing it takes the dimming away",
    #vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, {}) == 0
  )
end

local ENTRIES = { "alpha.lua", "two  blanks.txt", "zeta.lua", "src" }

-- ── netrw, the real one ──────────────────────────────────────────────────────
vim.g.netrw_liststyle = 0
if vim.fn.exists(":Explore") ~= 2 then
  vim.cmd("runtime plugin/netrwPlugin.vim")
  if vim.fn.exists(":Explore") ~= 2 then pcall(vim.cmd.packadd, "netrw") end
end
check("netrw is there", vim.fn.exists(":Explore") == 2)
vim.cmd("Explore " .. vim.fn.fnameescape(tmp))
local netrw = require("filetree.adapter.netrw")
local nbuf = vim.api.nvim_get_current_buf()
local nwin = vim.api.nvim_get_current_win()
check("netrw: the listing is on screen", vim.bo[nbuf].filetype == "netrw", vim.bo[nbuf].filetype)
vim.cmd("botright new")
check_lines(netrw, nbuf, vim.deepcopy(ENTRIES))
do
  -- a link line as netrw draws it (creating one needs a privilege on Windows)
  vim.bo[nbuf].modifiable = true
  vim.api.nvim_buf_set_lines(nbuf, -1, -1, false, { "gone@" })
  local n = netrw.get_node_at_line(nbuf, vim.api.nvim_buf_line_count(nbuf) - 1)
  check("netrw: a link says so, without its mark", n.is_link and n.name == "gone", vim.inspect(n))
end
for style, what in pairs({ [1] = "long", [2] = "wide", [3] = "tree" }) do
  vim.w[nwin].netrw_liststyle = style
  local got = 0
  for i = 0, vim.api.nvim_buf_line_count(nbuf) - 1 do
    if netrw.get_node_at_line(nbuf, i) then got = got + 1 end
  end
  check("netrw: the " .. what .. " listing answers nil instead of guessing", got == 0, got)
end
vim.cmd("close")
netrw.close()

-- ── oil and mini.files, stand-ins ────────────────────────────────────────────

---A tree buffer in a split, the focus back in the editor.
---@param ft string
---@param lines string[]
---@return integer bufnr
---@return integer winid
local function tree_buffer(ft, lines)
  vim.cmd("topleft vnew")
  local buf, win = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win()
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].filetype = ft
  vim.cmd("wincmd p")
  return buf, win
end

do
  local entries = {
    { name = "..", type = "directory" },
    { name = "src", type = "directory" },
    { name = "alpha.lua", type = "file" },
    { name = "two  blanks.txt", type = "file" },
    { name = "zeta.lua", type = "file" },
  }
  local lines = {}
  for i, e in ipairs(entries) do
    lines[i] = ("/%03d %s"):format(i, e.name)
  end
  local buf = tree_buffer("oil", lines)
  local remote = false
  package.loaded["oil"] = {
    get_entry_on_line = function(b, lnum)
      return b == buf and entries[lnum] or nil
    end,
    -- oil: without a buffer it answers for the current one, nil when that is no oil buffer
    get_current_dir = function(b)
      if remote or (b or vim.api.nvim_get_current_buf()) ~= buf then return nil end
      return tmp .. "/"
    end,
  }
  local oil = require("filetree.adapter.oil")
  check_lines(oil, buf, vim.deepcopy(ENTRIES))
  check(
    "oil: the root is the listed folder, also from the editor",
    oil.get_root_path() == tmp .. "/"
  )
  check("oil: `..` is no entry", oil.get_node_at_line(buf, 0) == nil)
  entries[5] = { name = "zeta.lua", type = "link", meta = { link = "alpha.lua" } }
  local link = oil.get_node_at_line(buf, 4)
  check("oil: a link says so, with its target", link.is_link and link.link_to == "alpha.lua")
  check("oil: a file is none", oil.get_node_at_line(buf, 2).is_link == nil)
  remote = true
  check("oil: a folder that is not on this disk answers nil", oil.get_node_at_line(buf, 1) == nil)
  vim.api.nvim_buf_delete(buf, { force = true })
end

do
  local names = { "src", "alpha.lua", "two  blanks.txt", "zeta.lua" }
  local buf, win = tree_buffer("minifiles", names)
  package.loaded["mini.files"] = {
    get_explorer_state = function()
      return { anchor = tmp, windows = { { win_id = win, path = tmp } } }
    end,
    get_fs_entry = function(b, lnum)
      if b ~= buf then error("not a mini.files buffer") end
      local name = names[lnum]
      return name
        and {
          name = name,
          path = tmp .. "/" .. name,
          fs_type = name == "src" and "directory" or "file",
        }
    end,
  }
  check_lines(require("filetree.adapter.mini_files"), buf, vim.deepcopy(ENTRIES))
  vim.api.nvim_buf_delete(buf, { force = true })
end

vim.fn.delete(tmp, "rf")
print(("\nflat_lines_spec: %d failed"):format(failures))
if failures > 0 then os.exit(1) end
