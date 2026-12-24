-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil
-- TESTS/open_literal_spec.lua -- every place that opens a file, writes one under a typed name or
-- changes the folder takes the name literally, with the opener of lib.nvim and with the fallback
-- for a lib.nvim that has none.
--
--   nvim --clean --headless -u NONE -l TESTS/open_literal_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
local api, eq = vim.api, t.eq
local windows = vim.fn.has("win32") == 1

-- The choosers and prompts of the features, answered here.
local choose ---@type fun(items: any[]): integer
local typed ---@type string
package.loaded["filetree.util.select"] = function(items, _, cb)
  local i = choose(items)
  cb(items[i], i)
end
package.loaded["ui.kit"] = {
  input = function(o)
    o.on_submit(typed)
    return true
  end,
}
-- `preview` hands an image to snacks by opening it.
package.loaded["snacks"] = { image = {
  supports = function()
    return true
  end,
} }

local LIB = "lib.nvim.buffer.open_literal"
local has_lib = pcall(require, LIB)
-- `fs.chdir` of a lib.nvim from before `fs.literal` lets `:cd` expand a `$NAME`.
local literal_chdir = pcall(require, "lib.nvim.fs.literal")

---@param name string
---@param config table
---@param adapter? table
local function feature(name, config, adapter)
  local mod = require("filetree.features." .. name)
  mod.setup(vim.tbl_extend("force", { enabled = true }, config), adapter or t.adapter)
  return mod
end

local variants = feature("fileops.open_variants", {})
local replace = feature("fileops.open_replace", {})
local smart_create =
  feature("fileops.smart_create", { ask_clipboard = false, auto_init_lua = false })
local template = feature(
  "fileops.create_from_template",
  { template_dir = t.path("templates"), open_after = true, prefer = "builtin" }
)
local buffer_save = feature("fileops.buffer_save", {})
local find_files = feature("search.find_files", { prefer = "builtin", reveal = false })
local diff = feature("compare.diff", {})
local preview = feature("ui.preview", { mode = "float", image = { backend = "snacks" } })
local native = require("filetree.native")

-- A name that is read as syntax leaves this folder behind in the cwd.
local MARK = t.path("marker")
---@return boolean
local function marked()
  local there = vim.uv.fs_stat(MARK) ~= nil
  if there then vim.uv.fs_rmdir(MARK) end
  return there
end

local function reset()
  vim.cmd("silent! tabonly! | silent! only! | silent! diffoff! | silent! %bwipeout!")
  api.nvim_set_current_dir(t.work)
  marked()
end

---@return string[]  the names in the windows of the tab page, sorted
local function shown()
  local names = {}
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    names[#names + 1] =
      vim.fs.normalize(api.nvim_buf_get_name(api.nvim_win_get_buf(win)), { expand_env = false })
  end
  table.sort(names)
  return names
end

---@param position string
local function view(position)
  return {
    position = position,
    win = position == "current" and api.nvim_get_current_win() or -1,
    buf = -1,
    is_open = function()
      return position == "current"
    end,
  }
end

---@type string[]  names every system accepts
local names = {
  "plain.txt",
  "with space.txt",
  "ümläut.txt",
  "a~b.txt",
  "$HOME",
  "`mkdir marker`",
  "a%b",
  "+x",
}
if not windows then table.insert(names, "line\nbreak") end

---@type { [1]: string, [2]: fun(rel: string, path: string) }[]  opens an existing file
local openers = {
  {
    "find_files",
    function(_, path)
      choose = function()
        return 1
      end
      find_files.find(vim.fs.dirname(path))
    end,
  },
  { "open_variants split", variants.open_split },
  { "open_variants vsplit", variants.open_vsplit },
  { "open_variants tab", variants.open_tabnew },
  { "open_replace", replace.open_replace },
  { "open_swap", replace.open_swap },
  {
    "smart_create (existing)",
    function(rel, path)
      t.at(vim.fs.dirname(rel))
      typed = vim.fs.basename(path)
      smart_create.create()
    end,
  },
  {
    "refs report",
    function(_, path)
      require("filetree.refs.report").jump({ file = path, line = 1, col = 1 })
    end,
  },
  {
    "native, tree in the window",
    function(_, path)
      native.open_path(view("current"), path)
    end,
  },
  {
    "native, node",
    function(_, path)
      native.open_node(view("left"), { path = path, data = { lnum = 2 } })
    end,
  },
}
for _, mode in ipairs({ "edit", "split", "vsplit", "tab", "preview" }) do
  table.insert(openers, {
    "native " .. mode,
    function(_, path)
      native.open_path(view("left"), path, mode)
    end,
  })
end
for _, name in ipairs({ "mini_files", "neotree", "netrw", "nvimtree", "oil" }) do
  local adapter = require("filetree.adapter." .. name)
  for _, mode in ipairs({ "edit", "split", "vsplit", "tab" }) do
    table.insert(openers, {
      name .. " " .. mode,
      function(_, path)
        adapter.open_file(path, mode)
      end,
    })
  end
end

---@param label string  Which opener is under test.
local function open_everything(label)
  for i, name in ipairs(names) do
    local folder = "files/" .. i
    local rel = folder .. "/" .. name
    t.put(rel, { "one", "two" })
    for _, opener in ipairs(openers) do
      reset()
      t.at(rel)
      local ok, err = pcall(opener[2], rel, t.path(rel))
      eq(
        ("%s: %s opens %q"):format(label, opener[1], name),
        { ok or err, vim.tbl_contains(shown(), t.path(rel)), marked() },
        { true, true, false }
      )
    end

    reset()
    local image = "images/" .. i .. "/" .. name .. ".png"
    t.put(image, { "x" })
    t.at(image)
    preview.toggle_or_open()
    eq(
      ("%s: preview opens the image %q"):format(label, name),
      { shown(), marked() },
      { { t.path(image) }, false }
    )

    for _, split in ipairs({ "vsplit", "topleft split" }) do
      reset()
      feature("compare.diff", { split = split })
      t.put("other/" .. i .. "/" .. name, { "one" })
      diff.stage(t.path(rel))
      local ok, res = pcall(diff.diff, t.path("other/" .. i .. "/" .. name))
      local got = shown()
      eq(
        ("%s: diff (%s) shows both %q"):format(label, split, name),
        { ok and res or tostring(res), got[2], got[3], marked() },
        { true, t.path(rel), t.path("other/" .. i .. "/" .. name), false }
      )
    end

    -- the ones that make the file
    reset()
    vim.fn.mkdir(t.path("new/" .. i), "p")
    t.at("new/" .. i)
    typed = name
    pcall(smart_create.create)
    eq(
      ("%s: smart_create makes and opens %q"):format(label, name),
      { shown(), t.ls("new/" .. i), marked() },
      { { t.path("new/" .. i .. "/" .. name) }, { name }, false }
    )
    vim.fn.delete(t.path("new/" .. i), "rf")

    reset()
    vim.fn.mkdir(t.path("new/" .. i), "p")
    choose = function(items)
      for row, item in ipairs(items) do
        if item.tmpl then return row end
      end
    end
    pcall(template.open, t.path("new/" .. i))
    eq(
      ("%s: create_from_template makes and opens %q"):format(label, name),
      { shown(), t.ls("new/" .. i), marked() },
      { { t.path("new/" .. i .. "/" .. name) }, { name }, false }
    )
    vim.fn.delete(t.path("new/" .. i), "rf")
  end
end

vim.fn.mkdir(t.path("templates"), "p")
t.put("templates/t.txt", { "from the template" })

if has_lib then open_everything("lib") end
package.loaded[LIB] = nil
package.preload[LIB] = function()
  error("not in this lib.nvim")
end
open_everything("fallback")

-- ── a relative name, an error ─────────────────────────────────────────────────
do
  local open_literal = require("filetree.util.open_literal")
  reset()
  t.put("+rel", { "x" })
  open_literal.open("+rel")
  eq("a relative name with a + is a name", shown(), { t.path("+rel") })
  api.nvim_buf_set_lines(0, 0, -1, false, { "changed" })
  local hidden = vim.o.hidden
  vim.o.hidden = false
  local ok, err = pcall(open_literal.open, t.path("files/1/plain.txt"))
  vim.o.hidden = hidden
  eq(
    "an error is raised as by :edit",
    { ok, tostring(err):find("E37", 1, true) ~= nil },
    { false, true }
  )
end

-- ── buffer_save ───────────────────────────────────────────────────────────────
do
  ---@param answer string
  local function save_as(answer)
    api.nvim_buf_set_lines(0, 0, -1, false, { "text" })
    buffer_save.ask_name = function(_, cb)
      cb(answer)
    end
    -- the window beside the one the focus is in
    vim.cmd("vsplit")
    buffer_save.save_adjacent()
  end
  for _, name in ipairs(names) do
    reset()
    vim.fn.mkdir(t.path("saved/$HOME"), "p")
    -- `:cd` replaces a $NAME even so, but only once
    vim.env.FT_OPEN_LITERAL = t.path("saved/$HOME")
    api.nvim_cmd({ cmd = "cd", args = { "$FT_OPEN_LITERAL" }, magic = { file = false } }, {})
    save_as(vim.fn.getcwd() .. "/" .. name)
    eq(
      ("buffer_save writes %q in the offered folder"):format(name),
      { t.ls("saved/$HOME"), t.cat("saved/$HOME/" .. name), marked() },
      { { name }, "text", false }
    )
    reset()
    vim.fn.delete(t.path("saved"), "rf")
  end
  vim.env.FT_OPEN_LITERAL = t.path("saved")
  vim.fn.mkdir(t.path("saved"), "p")
  save_as("$FT_OPEN_LITERAL/a.txt")
  eq("buffer_save resolves a typed $VAR", t.cat("saved/a.txt"), "text")
end

-- ── tree_traverse ─────────────────────────────────────────────────────────────
for _, name in ipairs(names) do
  if name == "$HOME" and not literal_chdir then
    print("  n/a  tree_traverse: $HOME -- this lib.nvim has no literal fs.chdir")
  else
    local dir = t.path("dirs/" .. name)
    vim.fn.mkdir(dir .. "/sub", "p")
    for _, case in ipairs({ "set_root", "open_cwd" }) do
      reset()
      local opened_in
      local adapter = {
        get_root_path = function()
          return dir .. "/sub"
        end,
        open_cwd = function()
          opened_in = vim.fn.getcwd()
        end,
      }
      if case == "set_root" then
        adapter.set_root = function(path)
          opened_in = path
        end
      end
      feature("nav.tree_traverse", { sync_cwd = case == "set_root" }, adapter).up()
      eq(("tree_traverse (%s) goes to %q"):format(case, name), {
        vim.fs.normalize(vim.fn.getcwd(), { expand_env = false }),
        vim.fs.normalize(opened_in, { expand_env = false }),
        marked(),
      }, { dir, dir, false })
    end
  end
end

-- ── netrw's own listing ───────────────────────────────────────────────────────
reset()
vim.cmd("silent! packadd netrw")
vim.cmd("runtime plugin/netrwPlugin.vim")
if vim.fn.exists(":Explore") == 2 then
  local netrw = require("filetree.adapter.netrw")
  local dirs = vim.list_extend({ "`mkdir marker`$" }, names)
  if not windows then table.insert(dirs, "*") end
  for i, name in ipairs(dirs) do
    reset()
    local dir = t.path("listed/" .. i .. "/" .. name)
    vim.fn.mkdir(dir, "p")
    netrw.set_root(dir)
    local curdir = vim.fs.normalize(vim.b.netrw_curdir or "", { expand_env = false })
    eq(("netrw lists %q"):format(name), { curdir, marked() }, { dir, false })
  end
else
  print("  n/a  netrw is not installed here")
end

reset()
api.nvim_set_current_dir(vim.fs.dirname(t.work))
t.finish("open_literal")
