-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil
-- TESTS/binding_surface.lua -- every key and every command of filetree.nvim on its own tree, read from what is really
-- bound with every feature on, and which sheet of TESTS/sheets/ presses it. Not a spec: `binding_sheets_spec.lua` fails
-- for one without a sheet, and
--
--   nvim --clean --headless -u NONE -l TESTS/binding_surface.lua
--
-- prints the table.

-- never the Neovim folders of the person, also when started directly (TESTS/own_dirs.lua)
dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/own_dirs.lua")

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local M = {}

---@class FiletreeTest.Surface.Entry
---@field id string  As in `surface` of TESTS/sheets/features.lua: `binding:<lhs>[@x]`, `command:Filetree <path>`.
---@field what string  The feature and its action, or the description of the tree's own key.
---@field where string  "files", "buffers", "git", "global", "command".

---What is bound. The tree is opened on `dir`, a git repository.
---@param dir string
---@return FiletreeTest.Surface.Entry[]
function M.collect(dir)
  local features = {}
  local base = here .. "/../lua/filetree/features"
  for area, kind in vim.fs.dir(base) do
    if kind == "directory" then
      for name in vim.fs.dir(base .. "/" .. area) do
        features[name] = { enabled = true }
      end
    end
  end
  require("filetree").setup({
    adapter = "native",
    native = { watch = false, views = { "files", "buffers", "git" } },
    features = features,
  })
  local view = require("filetree.native").ensure(dir)
  view:open("left")
  local out, seen = {}, {}
  local canon = require("filetree.util.key_conflicts").canon
  local function add(id, what, where)
    if seen[id] then return end
    seen[id] = true
    out[#out + 1] = { id = id, what = what, where = where }
  end
  ---@param where string
  local function buffer_keys(where)
    local named = require("filetree.native.action.features").keys(view.buf)
    for _, mode in ipairs({ "n", "x" }) do
      for _, map in ipairs(vim.api.nvim_buf_get_keymap(view.buf, mode)) do
        local owner = mode == "n" and named[canon(map.lhs)]
        local lhs = M.spell(map.lhs)
        add(
          "binding:" .. lhs .. (mode == "x" and "@x" or ""),
          owner and (owner.feature .. "." .. owner.action)
            or (map.desc or ""):gsub("^%[?filetree%]?:? ?", ""),
          where
        )
      end
    end
  end
  -- the features bind their keys a moment after the buffer is made, `?` with the last ones
  assert(
    vim.wait(10000, function()
      return vim.fn.maparg("?", "n") ~= "" and vim.fn.maparg("d", "n") ~= ""
    end, 5),
    "the features bound no keys"
  )
  buffer_keys("files")
  for _, name in ipairs({ "buffers", "git" }) do
    vim.api.nvim_set_current_win(view.win)
    vim.api.nvim_feedkeys('"', "mx", false)
    assert(
      vim.wait(10000, function()
        return vim.b[view.buf].filetree_view == name
      end, 5),
      "no view " .. name
    )
    vim.wait(50)
    buffer_keys(name)
  end
  for _, map in ipairs(vim.api.nvim_get_keymap("n")) do
    if (map.desc or ""):find("filetree", 1, true) then
      add("binding:" .. M.spell(map.lhs), map.desc, "global")
    end
  end
  for _, path in ipairs(M.commands()) do
    add("command:Filetree " .. path, "", "command")
  end
  return out
end

---Every command, `command_paths()` and what it leaves out: a group that does something without a further word
---(`:Filetree sort`), and the one that is a route only.
---@return string[]
function M.commands()
  local paths = require("filetree.commands").command_paths()
  local tree
  for i = 1, 20 do
    local name, value = debug.getupvalue(require("filetree.commands").command_paths, i)
    if name == "TREE" then tree = value end
  end
  for name, group in pairs(assert(tree, "no TREE in filetree.commands")) do
    if type(group) == "table" and group[""] then paths[#paths + 1] = name end
  end
  paths[#paths + 1] = "wholocks"
  table.sort(paths)
  return paths
end

---One spelling per key: `<leader>` for the leader, the names of keys as they are read back.
---@param lhs string
---@return string
function M.spell(lhs)
  local keys = vim.fn.keytrans(vim.api.nvim_replace_termcodes(lhs, true, true, true))
  local leader = vim.fn.keytrans(vim.g.mapleader or "\\")
  if #keys > #leader and vim.startswith(keys, leader) then
    keys = "<leader>" .. keys:sub(#leader + 1)
  end
  return (keys:gsub("<lt>", "<"))
end

---The sheets, with what each one presses and the ids its functionality names.
---@return { id: string, pressed: table<string, true>, typed: string[], surface: table<string, true> }[]
function M.sheets()
  local by_feature = {}
  for _, feature in ipairs(dofile(here .. "/sheets/features.lua")) do
    by_feature[feature.id] = feature.surface or {}
  end
  local out = {}
  for name in vim.fs.dir(here .. "/sheets") do
    if name:find("%.sheet%.lua$") then
      local sheet = dofile(here .. "/sheets/" .. name)
      local item = { id = sheet.id, pressed = {}, typed = {}, surface = {} }
      for _, id in ipairs(by_feature[sheet.feature] or {}) do
        item.surface[id] = true
      end
      for _, step in ipairs(sheet.steps or {}) do
        -- a click has a place, which only code knows
        for button in (step.lua or ""):gmatch('nvim_input%(%(?"(<[%w-]*Mouse>)') do
          item.pressed[button] = true
        end
        -- nor can a step hold the path of the project a command is given
        for command in (step.lua or ""):gmatch('nvim_input%(":(Filetree [%w ]-) "') do
          item.typed[#item.typed + 1] = command
        end
        local keys = step.keys or step.input
        if keys then
          -- a count in front, and in visual mode the selection
          local bare = keys:gsub("^%d+", ""):gsub("^ (.)", "<leader>%1") -- the sheets with a leader set <Space>
          item.pressed[M.spell(bare)] = true
          local visual = keys:match("^[Vv]%d*[jkG]*(.+)$")
          if visual then item.pressed[M.spell(visual) .. "@x"] = true end
          local command = keys:match("^:(Filetree.-)<CR>$")
          if command then item.typed[#item.typed + 1] = command end
        end
      end
      out[#out + 1] = item
    end
  end
  table.sort(out, function(a, b)
    return a.id < b.id
  end)
  return out
end

---The command of a typed line without its arguments: `:Filetree sort reverse` is not `:Filetree sort`.
---@param typed string
---@return string|nil
function M.command_of(typed)
  local best
  for _, path in ipairs(M.commands()) do
    local command = "Filetree " .. path
    if (typed == command or vim.startswith(typed, command .. " ")) and #command > #(best or "") then
      best = command
    end
  end
  return best
end

---The sheets that press an entry as a step of its own AND whose functionality names it: `<CR>` in a dialog is not
---the `<CR>` of the tree.
---@param entry FiletreeTest.Surface.Entry
---@param sheets table[]  `M.sheets()`
---@return string[]
function M.pressed_by(entry, sheets)
  local out = {}
  local lhs = entry.id:match("^binding:(.*)$")
  local command = entry.id:match("^command:(.*)$")
  for _, sheet in ipairs(sheets) do
    if sheet.surface[entry.id] then
      local hit = lhs and sheet.pressed[lhs]
      for _, typed in ipairs(command and sheet.typed or {}) do
        hit = hit or M.command_of(typed) == command
      end
      if hit then out[#out + 1] = sheet.id end
    end
  end
  return out
end

if arg and arg[0] and vim.fs.basename(arg[0]) == "binding_surface.lua" then
  local t = dofile(here .. "/fake_tree.lua")
  vim.fn.mkdir(t.path("repo/.git"), "p")
  local sheets = M.sheets()
  local left = 0
  for _, entry in ipairs(M.collect(t.path("repo"))) do
    local by = M.pressed_by(entry, sheets)
    if #by == 0 then left = left + 1 end
    io.stdout:write(
      ("| `%s` | %s | %s | %s |\n"):format(
        entry.id,
        entry.where,
        entry.what,
        table.concat(by, ", ")
      )
    )
  end
  io.stdout:write(left .. " without a sheet\n")
  vim.fn.delete(t.work, "rf")
  vim.cmd("qa!")
end

return M
