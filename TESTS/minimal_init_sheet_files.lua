-- TESTS/minimal_init_sheet_files.lua -- the child editor of the sheets that press the keys and type the commands
-- (`minit = "TESTS/minimal_init_sheet_files.lua"`): TESTS/minimal_init.lua first, then `_G.B`, a small bench for the
-- `lua`, `wait` and `expect` steps. The steps press; `B` only prepares, puts the cursor on a row and looks at the disk
-- and at the screen.
--
-- Nothing of the machine is reached: the clipboard is a table, the programs that would open something outside the
-- editor are recorded, and what goes to the trash goes to a folder of the sheet (`XDG_DATA_HOME`, the way without `gio`
-- and `trash-put`, on every system). Everything lies in the sandbox of the child.

local base = dofile(
  vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p"))
    .. "/minimal_init.lua"
)

for _, what in ipairs({ "data", "state", "cache" }) do
  vim.fn.mkdir(vim.fn.stdpath(what), "p")
end

vim.opt.shortmess:append("IAF")
vim.o.laststatus, vim.o.cmdheight = 0, 3
vim.o.ruler, vim.o.showmode, vim.o.swapfile = false, false, false
vim.o.mouse, vim.o.mousemodel = "a", "extend"
vim.g.have_nerd_font = false

local B = { said = {}, clip = nil, opened = {} }
_G.B = B

-- ── the machine, replaced ─────────────────────────────────────────────────────

local function put_clip(lines)
  B.clip = table.concat(lines, "\n")
end
local function get_clip()
  return vim.split(B.clip or "", "\n", { plain = true })
end
vim.g.clipboard = {
  name = "sheet",
  copy = { ["+"] = put_clip, ["*"] = put_clip },
  paste = { ["+"] = get_clip, ["*"] = get_clip },
}
vim.ui.open = function(what)
  B.opened[#B.opened + 1] = what
  return {
    wait = function()
      return { code = 0 }
    end,
  }, nil
end
-- What is said is kept whole, and shown on one line: a long message would stop the sheet at a hit-enter prompt.
vim.notify = function(msg)
  B.said[#B.said + 1] = tostring(msg)
  local line = vim.split(tostring(msg), "\n")[1]
  vim.api.nvim_echo({ { vim.fn.strcharpart(line, 0, vim.o.columns - 12) } }, false, {})
end

-- ── the project ───────────────────────────────────────────────────────────────

---@param rel string
---@return string
function B.path(rel)
  return rel == "" and B.dir or (B.dir .. "/" .. rel)
end

---@param rel string  With a "/" at the end: a folder.
---@param text? string
function B.put(rel, text)
  if rel:sub(-1) == "/" then return vim.fn.mkdir(B.path(rel), "p") end
  vim.fn.mkdir(vim.fs.dirname(B.path(rel)), "p")
  local file = assert(io.open(B.path(rel), "wb"))
  file:write(text or rel)
  file:close()
end

---@param rel string
---@return string|nil
function B.cat(rel)
  local file = io.open(B.path(rel), "rb")
  if not file then return nil end
  local text = file:read("*a")
  file:close()
  return text
end

---Everything on disk, "a.txt lib/ lib/b.txt": one look at it says what changed and what did not.
---@return string
function B.disk()
  local out = {}
  for name, kind in vim.fs.dir(B.dir, { depth = 8 }) do
    if not (name .. "/"):find("^%.git/") then
      out[#out + 1] = name .. (kind == "directory" and "/" or kind == "link" and "@" or "")
    end
  end
  table.sort(out)
  return table.concat(out, " ")
end

---Make the project, set filetree up on its own tree and open it on the left, the cursor in it.
---@param opts { files: string[], text?: table<string, string>, features?: table, native?: table, open?: string[], setup?: table }
function B.start(opts)
  local temp = vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname()))
  B.dir = ("%s/files_%d/proj"):format(vim.fs.normalize(temp), vim.uv.hrtime())
  vim.fn.mkdir(B.dir, "p")
  for _, rel in ipairs(opts.files) do
    B.put(rel, opts.text and opts.text[rel])
  end
  vim.cmd.cd(vim.fn.fnameescape(B.dir))
  B.editor = vim.api.nvim_get_current_win()
  local off = { enabled = false }
  require("filetree").setup(vim.tbl_deep_extend("force", {
    adapter = "native",
    deps_popup = false,
    native = vim.tbl_extend("force", { watch = false, width = 34 }, opts.native or {}),
    features = vim.tbl_deep_extend("force", {
      file_watcher = off,
      auto_reveal = off,
      git_status = off,
      session = off,
      close_on_open = off,
    }, opts.features or {}),
  }, opts.setup or {}))
  B.adapter = require("filetree").adapter()
  B.adapter.toggle_at("left", { dir = B.dir })
  for _, rel in ipairs(opts.open or {}) do
    B.adapter.expand_node({ path = B.path(rel) })
  end
  B.focus()
end

-- ── the tree and the screen ───────────────────────────────────────────────────

function B.tree()
  return B.adapter.get_winid()
end
function B.focus()
  if B.tree() then vim.api.nvim_set_current_win(B.tree()) end
end

---The keys of the features are bound a moment after the tree is drawn.
---@return boolean
function B.ready()
  return B.tree() ~= nil and vim.fn.maparg("?", "n") ~= "" and B.back()
end

---Put the cursor of the tree on an entry; raises when the tree does not show it. Forgets what was said.
---@param rel string
function B.at(rel)
  B.focus()
  local line = assert(B.adapter.get_node_line(B.path(rel)), "not in the tree: " .. rel)
  vim.api.nvim_win_set_cursor(B.tree(), { line, 0 })
  B.said = {}
end

---@return string|nil  The entry under the cursor of the tree.
function B.node()
  local node = B.adapter.get_current_node()
  if not node then return nil end
  return (vim.fs.normalize(node.path):sub(#B.dir + 2))
end

---@return string  The screen, a line per row.
function B.screen()
  vim.cmd.redraw()
  local rows = {}
  for row = 1, vim.o.lines do
    local cells = {}
    for col = 1, vim.o.columns do
      cells[col] = vim.fn.screenstring(row, col)
    end
    rows[row] = table.concat(cells)
  end
  return table.concat(rows, "\n")
end

---@param text string
---@return boolean
function B.see(text)
  return B.screen():find(text, 1, true) ~= nil
end

---Whether the tree window on the screen has these names, one per row, and none of `without`.
---@param names string
---@param without? string
---@return boolean
function B.shows(names, without)
  local info = vim.fn.getwininfo(B.tree())[1]
  local rows = vim.list_slice(vim.split(B.screen(), "\n"), info.winrow, info.winrow + info.height)
  local text = {}
  for _, row in ipairs(rows) do
    text[#text + 1] = vim.fn.strcharpart(row, info.wincol - 1, info.width)
  end
  local shown = {}
  for word in table.concat(text, " "):gmatch("%S+") do
    shown[word] = true
  end
  for name in names:gmatch("%S+") do
    if not shown[name] then return false end
  end
  for name in (without or ""):gmatch("%S+") do
    if shown[name] then return false end
  end
  return true
end

---@param text string
---@return boolean
function B.heard(text)
  return table.concat(B.said, "\n"):find(text, 1, true) ~= nil
end

---Whether a float with the focus asks something with `text` in it.
---@param text string
---@return boolean
function B.asks(text)
  return vim.api.nvim_win_get_config(0).relative ~= "" and B.see(text)
end

---The same for a prompt that takes text: typed before Insert mode is on, a name would be commands.
---@param text string
---@return boolean
function B.prompts(text)
  return B.asks(text) and vim.api.nvim_get_mode().mode == "i"
end

---Whether every question is gone and the cursor is back in the tree.
---@return boolean
function B.back()
  return vim.api.nvim_get_current_win() == B.tree() and vim.api.nvim_get_mode().mode == "n"
end

---Whether the question with `text` in it stands long enough for its letters and digits: one that comes unasked takes
---them half a second after it was shown.
---@param text string
---@return boolean
function B.ripe(text)
  if not B.asks(text) then
    B.since = nil
    return false
  end
  B.since = B.since or vim.uv.now()
  if vim.uv.now() - B.since < 700 then return false end
  B.since = nil
  return true
end

---The file in the editor window.
---@return string
function B.file()
  local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(B.editor))
  return (vim.fs.normalize(name):sub(#B.dir + 2))
end

-- ── a trash of its own ────────────────────────────────────────────────────────

---Before `B.start`, on every system: a trash that is a folder of this sheet, never the one of the machine. It is the
---trash filetree uses on Linux without `gio` and `trash-put`, below `XDG_DATA_HOME`: records and items as the
---specification has them. Elsewhere the modules of the trash, and no other, are told they are on Linux. What is asked,
---deleted and put back is the same code; PowerShell, Finder and the real bins are not in it (the sheets
---`filetree.trash` and `filetree.trash-real`).
function B.own_trash()
  local executable = vim.fn.executable
  -- `trash` is said to be there: that turns the feature on, and on Linux it is never run
  vim.fn.executable = function(name)
    if name == "gio" or name == "trash-put" then return 0 end
    if name == "trash" then return 1 end
    return executable(name)
  end
  B.data = vim.fs.normalize(vim.fn.tempname()) .. "_data"
  vim.fn.mkdir(B.data, "p")
  vim.env.XDG_DATA_HOME = B.data

  local system = "filetree.util.platform"
  local real = require(system)
  if real.current() == "linux" then return end
  local parts = {}
  for _, name in ipairs({ "platform", "guard", "recycle", "undo" }) do
    parts[#parts + 1] = "filetree.features.fileops.trash." .. name
    require(parts[#parts]) -- once as it is, so that all they need is loaded with the real answer
  end
  for _, name in ipairs(parts) do
    package.loaded[name] = nil
  end
  local function no()
    return false
  end
  package.loaded[system] = setmetatable({
    is_windows = no,
    is_wsl = no,
    is_mac = no,
    is_linux = function()
      return true
    end,
    current = function()
      return "linux"
    end,
  }, { __index = real })
  for _, name in ipairs(parts) do
    require(name)
  end
  package.loaded[system] = real
  if not real.is_windows() then return end

  -- Windows has no `mv`
  local spawn = vim.system
  vim.system = function(cmd, opts, on_exit) ---@diagnostic disable-line: duplicate-set-field
    if type(cmd) ~= "table" or cmd[1] ~= "mv" then return spawn(cmd, opts, on_exit) end
    local to, code, why = cmd[#cmd], 0, ""
    for i = 2, #cmd - 1 do
      local into = vim.fn.isdirectory(to) == 1 and to .. "/" .. vim.fs.basename(cmd[i]) or to
      local ok, err = vim.uv.fs_rename(cmd[i], into)
      if not ok then
        code, why = 1, tostring(err)
      end
    end
    local result = { code = code, signal = 0, stdout = "", stderr = why }
    if on_exit then vim.defer_fn(function()
      on_exit(result)
    end, 20) end
    return {
      pid = 0,
      wait = function()
        return result
      end,
      kill = function() end,
      is_closing = function()
        return true
      end,
    }
  end
end
---Whether `name` is what `U` brings back next. An item lies in the trash a moment before its delete is over.
---@param name string
---@return boolean
function B.undoes(name)
  local last = require("filetree.features.fileops.trash.undo").last()
  return last ~= nil and last.name == name
end
---@return string  The names in it, sorted.
function B.trash()
  local dir = B.data .. "/Trash/files"
  if vim.fn.isdirectory(dir) == 0 then return "" end
  local names = vim.fn.readdir(dir)
  table.sort(names)
  return table.concat(names, " ")
end

return base
