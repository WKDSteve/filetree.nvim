-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil
-- TESTS/trash_asset_picker_spec.lua -- "Inspect first" lists the assets of a document and the ticked ones go with
-- it. Real keys in a child editor with a UI, the real `d` of a tree buffer and the real dialogs. The trash is a
-- folder of the spec: nothing reaches the one of the machine, and what is deleted for good lies in the spec's own
-- temporary folder.
--
--   nvim --clean --headless -u NONE -l TESTS/trash_asset_picker_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

local child = vim.fn.jobstart(
  { vim.v.progpath, "--embed", "--clean", "-u", "NONE", "-n", "-i", "NONE" },
  { rpc = true }
)
local function lua(code, ...)
  return vim.rpcrequest(child, "nvim_exec_lua", code, { ... })
end
local function keys(text)
  vim.rpcrequest(child, "nvim_input", text)
  vim.wait(30) -- taken before the next look
end
---Wait until `code` is true in the child.
local function wait(code, what)
  local ok = vim.wait(10000, function()
    return lua("return " .. code)
  end, 10)
  assert(ok, "never happened: " .. (what or code) .. "\n" .. lua("return _G.said_all()"))
end
vim.rpcrequest(child, "nvim_ui_attach", 110, 30, { rgb = true })
vim.rpcrequest(child, "nvim_set_option_value", "runtimepath", vim.o.runtimepath, {})
vim.fn.mkdir(t.path("bin"), "p")

lua(
  [[
    local bin = ...
    _G.said = {}
    vim.notify = function(msg) _G.said[#_G.said + 1] = tostring(msg) end
    _G.said_all = function() return table.concat(_G.said, "\n") end
    local n = 0
    local function into_bin(path)
      n = n + 1
      local ok = vim.uv.fs_rename(path, bin .. "/" .. n .. "-" .. vim.fs.basename(path))
      return { ok = ok == true }
    end
    package.loaded["filetree.features.fileops.trash.platform"] = {
      available = function() return true end,
      send = function(path, cb) cb(into_bin(path)) end,
    }
    package.loaded["filetree.features.fileops.trash.guard"] = {
      counts_links = function() return true end,
      send = function(paths, cb) cb(vim.tbl_map(into_bin, paths)) end,
    }
    local ft = require("filetree")
    ft.register_adapter(setmetatable({
      name = "picker-spec",
      filetypes = { "fake-tree" },
      is_available = function() return true end,
      get_current_node = function() return _G.node end,
      get_winid = function() return nil end,
      refresh = function() return true end,
    }, { __index = function() return function() return false end end }))
    _G.configure = function(mode, on_delete, dry_run)
      ft.setup({
        adapter = "picker-spec",
        deps_popup = false,
        refs = { picker = "quickfix", outgoing_assets = { enabled = true, on_delete = on_delete } },
        features = { trash = { enabled = true, confirm = true, mode = mode, dry_run = dry_run == true } },
      })
      -- `d` is bound as a tree buffer attaches: a new one for the new setup
      vim.cmd("silent! %bwipeout!")
      vim.cmd("enew")
      vim.bo.buftype = "nofile"
      vim.bo.filetype = "fake-tree"
      _G.tree = vim.api.nvim_get_current_win()
    end
    _G.floats = function()
      return #vim.tbl_filter(function(w)
        return vim.api.nvim_win_get_config(w).relative ~= ""
      end, vim.api.nvim_list_wins())
    end
    _G.list_open = function() return vim.bo.filetype == "filetree-asset-picker" end
    _G.dialog_open = function() return vim.bo.filetype == "lib-kit-confirm" end
    _G.lines = function() return vim.api.nvim_buf_get_lines(0, 0, -1, false) end
    _G.text = function() return table.concat(_G.lines(), "\n") end
    -- a dialog wraps its question: in one line
    _G.flat = function() return (_G.text():gsub("%s+", " ")) end
    _G.here = function() return vim.api.nvim_get_current_line() end
    _G.title = function()
      local out = {}
      for _, chunk in ipairs(vim.api.nvim_win_get_config(0).title or {}) do out[#out + 1] = chunk[1] end
      return table.concat(out)
    end
    _G.configure("trash", "ask")
  ]],
  t.path("bin")
)

local grace = 500 -- ms: the real one, until the two checks of it below are done
local function past_grace()
  vim.wait(grace + 100)
end
---The moment in which a new dialog or list takes no key has been looked at: from here on it is a short one, which
---`past_grace` still waits out.
local function short_grace()
  grace = 40
  lua(
    [[local ms = ...
    require("filetree.features.fileops.trash.asset_picker").GRACE_MS = ms
    require("lib.nvim.ui.kit.confirm").ASK_HOTKEY_GRACE_MS = ms]],
    grace
  )
end

---A project `name`: `Test.md` with the assets `a.png` and `b.png`, and whatever `extra` puts there.
---@param name string
---@param links string[]?  asset names the document links to
local function project(name, links)
  t.put(name .. "/.luarc.json", { "{}" })
  local lines = { "# Test" }
  for _, asset in ipairs(links or { "a.png", "b.png" }) do
    t.put(name .. "/assets/" .. asset, { asset })
    lines[#lines + 1] = "![x](assets/" .. asset .. ")"
  end
  t.put(name .. "/Test.md", lines)
end

local function there(rel)
  return vim.uv.fs_stat(t.path(rel)) ~= nil
end

---`d` on the document of `name`; returns with the question open and past its half second.
local function press_d(name)
  lua(
    [[local path = ...
      for _, w in ipairs(vim.api.nvim_list_wins()) do
        if vim.api.nvim_win_get_config(w).relative ~= "" then vim.api.nvim_win_close(w, true) end
      end
      vim.api.nvim_set_current_win(_G.tree)
      _G.said = {}
      _G.node = { path = path, name = vim.fs.basename(path), type = "file" }]],
    t.path(name .. "/Test.md")
  )
  keys("d")
  wait("_G.dialog_open()", "the question of `d`")
  past_grace()
end

---`d`, then "Inspect first"; returns once the list is there (within its half second).
local function open_list(name)
  press_d(name)
  keys("i")
  wait("_G.list_open()", "the list of the assets")
end

---Put the cursor of the list on the line that holds `text`, by `j` and `k`.
local function on(text)
  for _, key in ipairs({ "j", "k" }) do
    for _ = 1, 200 do
      if lua("return _G.here():find(..., 1, true) ~= nil", text) then return end
      keys(key)
    end
  end
  error("no line with " .. text .. ":\n" .. lua("return _G.text()"))
end

local function closed()
  wait("_G.floats() == 0", "every float closed")
  vim.wait(100)
end

---Wait for the closing line of a delete.
local function deleted()
  wait([[_G.said_all():find("to trash", 1, true) ~= nil
    or _G.said_all():find("Permanently deleted", 1, true) ~= nil]])
  closed()
end

-- ── two assets, one unticked ──────────────────────────────────────────────────
project("one")
press_d("one")
t.eq(
  '"Inspect first" is offered without any incoming reference',
  lua([[return _G.text():find("Inspect first", 1, true) ~= nil]]),
  true
)
keys("i")
wait("_G.list_open()")
t.eq("title", lua("return vim.trim(_G.title())"), "Trash Test.md: 2 assets")
t.eq("the list", lua("return _G.lines()"), {
  "  [x] assets/a.png",
  "  [x] assets/b.png",
  "  ----",
  "  Trash file + 2 asset(s)",
  "  Back",
})
t.eq("the cursor starts on the first asset", lua("return _G.here()"), "  [x] assets/a.png")

-- keys typed as it opens: none of them is taken (one at a time, so that a key that is taken shows)
keys("<CR>")
t.eq("<CR> as the list opens: nothing unticked", lua("return _G.here()"), "  [x] assets/a.png")
keys("j")
t.eq("`j` as it opens: not moved", lua("return _G.here()"), "  [x] assets/a.png")
keys("<Esc>")
t.eq("<Esc> as it opens: still there", lua("return _G.list_open()"), true)
past_grace()
keys("j")
keys("<CR>")
t.eq("<CR> unticks", lua("return _G.here()"), "  [ ] assets/b.png")
t.eq("... and the counter follows", lua("return _G.lines()[4]"), "  Trash file + 1 asset(s)")
keys("<CR>")
keys("<CR>")
t.eq("... as often as pressed", lua("return _G.here()"), "  [ ] assets/b.png")
keys("j")
t.eq("`j` passes over the separator", lua("return _G.here()"), "  Trash file + 1 asset(s)")
keys("<CR>")
deleted()
t.eq(
  "the document and the ticked asset are gone, the other one stays",
  { there("one/Test.md"), there("one/assets/a.png"), there("one/assets/b.png") },
  { false, false, true }
)

-- ── typed ahead of the list, in one go with the answer before it ───────────────
project("ahead")
press_d("ahead")
keys("i<CR>jj<CR><Esc>")
wait("_G.list_open()", "the list after keys typed ahead")
vim.wait(150)
t.eq(
  "typed ahead of the list: none of it is taken",
  { lua("return _G.here()"), lua("return _G.lines()[4]"), there("ahead/Test.md") },
  { "  [x] assets/a.png", "  Trash file + 2 asset(s)", true }
)

short_grace()

-- ── nothing ticked ────────────────────────────────────────────────────────────
project("none")
open_list("none")
past_grace()
keys("<CR>")
keys("j<CR>")
t.eq("all unticked: the line says so", lua("return _G.lines()[4]"), "  Trash file only")
on("Trash file only")
keys("<CR>")
deleted()
t.eq(
  "... and only the document goes",
  { there("none/Test.md"), there("none/assets/a.png"), there("none/assets/b.png") },
  { false, true, true }
)

-- ── back ──────────────────────────────────────────────────────────────────────
project("back")
for _, way in ipairs({ "<Esc>", "q", "Back" }) do
  open_list("back")
  past_grace()
  if way == "Back" then
    on("Back")
    keys("<CR>")
  else
    keys(way)
  end
  wait("_G.dialog_open()", "the question again after " .. way)
  t.eq(
    way .. " leads back to the question, nothing is deleted",
    { there("back/Test.md"), there("back/assets/a.png"), there("back/assets/b.png") },
    { true, true, true }
  )
end

-- ── the window closed from outside ────────────────────────────────────────────
open_list("back")
lua("vim.cmd('close!')")
vim.wait(300)
t.eq(
  "`:close` is a cancel",
  { lua("return _G.floats()"), there("back/Test.md"), there("back/assets/a.png") },
  { 0, true, true }
)

-- ── an asset that changes while the list is open ──────────────────────────────
project("changed")
open_list("changed")
t.put("changed/assets/a.png", { "rewritten while the list was open" })
past_grace()
on("Trash file")
keys("<CR>")
deleted()
t.eq(
  "the rewritten asset stays, the other goes",
  { there("changed/Test.md"), there("changed/assets/a.png"), there("changed/assets/b.png") },
  { false, true, false }
)
t.eq(
  "... and it is said",
  lua([[return _G.said_all():find("Asset left in place, it changed", 1, true) ~= nil]]),
  true
)

-- ── references first, then the list; kept rows ────────────────────────────────
project("kept", { "a.png", "c.png" })
t.put("kept/index.md", { "[doc](Test.md)" })
t.put("kept/other.md", { "![c](assets/c.png)" })
press_d("kept")
keys("i")
wait([[vim.bo.buftype == "quickfix"]], "the references")
keys(":Filetree mdrefs confirm<CR>")
wait("_G.list_open()", "the list after the references")
t.eq("the list with a kept asset", lua("return _G.lines()"), {
  "  [x] assets/a.png",
  "   -  assets/c.png   kept: referenced by other.md",
  "  ----",
  "  Trash file + 1 asset(s)",
  "  Back",
})
past_grace()
keys("j")
t.eq("`j` passes over the kept row", lua("return _G.here()"), "  Trash file + 1 asset(s)")
keys("k")
t.eq("`k` too", lua("return _G.here()"), "  [x] assets/a.png")
lua("vim.api.nvim_win_set_cursor(0, { 2, 0 })")
keys("<CR>")
t.eq(
  "<CR> on a kept row does nothing",
  { lua("return _G.list_open()"), lua("return _G.lines()[2]") },
  { true, "   -  assets/c.png   kept: referenced by other.md" }
)
on("Trash file")
keys("<CR>")
deleted()
t.eq(
  "references marked, the ticked asset gone, the kept one there",
  { there("kept/Test.md"), there("kept/assets/a.png"), there("kept/assets/c.png") },
  { false, false, true }
)
t.eq("... the link is marked", t.cat("kept/index.md"), "[doc](REF!)")

-- ── only kept assets: the cursor starts on "Back" ─────────────────────────────
project("shared", { "c.png" })
t.put("shared/index.md", { "[doc](Test.md)" })
t.put("shared/other.md", { "![c](assets/c.png)" })
press_d("shared")
keys("i")
wait([[vim.bo.buftype == "quickfix"]])
keys(":Filetree mdrefs confirm<CR>")
wait("_G.list_open()")
t.eq(
  "nothing to tick: the cursor is on Back",
  { lua("return _G.here()"), lua("return vim.trim(_G.title())") },
  { "  Back", "Trash Test.md: 0 assets" }
)
past_grace()
keys("k")
t.eq("... the other line takes the file only", lua("return _G.here()"), "  Trash file only")
keys("<CR>")
deleted()
t.eq(
  "... the document alone",
  { there("shared/Test.md"), there("shared/assets/c.png") },
  { false, true }
)

-- ── "auto": no list ───────────────────────────────────────────────────────────
lua([[_G.configure("trash", "auto")]])
project("auto")
press_d("auto")
t.eq(
  '"auto": no "Inspect first"',
  lua([[return _G.text():find("Inspect", 1, true)]]) == vim.NIL,
  true
)
keys("y")
deleted()
t.eq(
  "... yes takes them all",
  { there("auto/Test.md"), there("auto/assets/a.png"), there("auto/assets/b.png") },
  { false, false, false }
)

-- ── permanent ─────────────────────────────────────────────────────────────────
lua([[_G.configure("permanent", "ask")]])
project("forever")
open_list("forever")
t.eq(
  "permanent: said in the title and in the line",
  { lua("return vim.trim(_G.title())"), lua("return _G.lines()[4]") },
  { "Delete permanently Test.md: 2 assets", "  Delete file + 2 asset(s) permanently" }
)
past_grace()
keys("j<CR>")
on("Delete file")
keys("<CR>")
wait("_G.dialog_open()", "the typed question")
t.eq("... it asks before anything goes", there("forever/Test.md"), true)
past_grace()
keys("e") -- "Delete …": not its first letter, the tree deletes with that one
wait([[vim.fn.mode() == "i"]], "the line to type in")
keys("yes<CR>")
closed()
t.eq(
  "... another word deletes nothing",
  { there("forever/Test.md"), there("forever/assets/a.png") },
  { true, true }
)
open_list("forever")
past_grace()
keys("j<CR>")
on("Delete file")
keys("<CR>")
wait("_G.dialog_open()")
past_grace()
keys("e")
wait([[vim.fn.mode() == "i"]])
keys("delete<CR>")
deleted()
t.eq(
  "... `delete` does, what stayed ticked and no more",
  { there("forever/Test.md"), there("forever/assets/a.png"), there("forever/assets/b.png") },
  { false, false, true }
)

-- ── permanent: more than the one file is typed, from every dialog ─────────────
---The typed question is open: answer it with `word`.
local function type_word(word)
  wait(
    [[_G.dialog_open() and _G.flat():find("U cannot bring", 1, true) ~= nil]],
    "the typed question"
  )
  past_grace()
  keys("e")
  wait([[vim.fn.mode() == "i"]], "the line to type in")
  keys(word .. "<CR>")
end

local function left(name)
  return {
    there(name .. "/Test.md"),
    there(name .. "/assets/a.png"),
    there(name .. "/assets/b.png"),
  }
end

---Whether anything is left to type: false once the floats are gone with no question in between.
local function no_typing(what)
  vim.wait(300)
  t.eq(what .. ": nothing to type", lua("return _G.floats()"), 0)
end

---Whether the open dialog holds `text`.
local function asks(text)
  return lua("return _G.flat():find(..., 1, true) ~= nil", text)
end

project("first")
press_d("first")
t.eq(
  "permanent: the button of the first dialog says what goes, and for good",
  { asks("Delete file + 2 asset(s) permanently"), asks("remove assets") },
  { true, false }
)
project("first-refs")
t.put("first-refs/index.md", { "[doc](Test.md)" })
press_d("first-refs")
t.eq("... with references too", asks("Delete file + 2 asset(s) permanently"), true)
lua([[_G.configure("trash", "ask")]])
project("first-trash")
press_d("first-trash")
t.eq(
  "to the trash: the button is as it was",
  { asks("Delete + remove assets"), asks("permanently") },
  { true, false }
)
lua([[_G.configure("permanent", "ask")]])
press_d("first")
keys("e") -- "Delete file + 2 asset(s) permanently"
wait([[_G.flat():find("for good?", 1, true) ~= nil]], "the typed question of the first dialog")
t.eq('"Delete + remove assets", permanent: typed, with the number of assets', {
  lua([[return _G.flat():find("Delete Test.md and 2 asset(s) for good?", 1, true) ~= nil]]),
  left("first"),
}, { true, { true, true, true } })
type_word("yes")
closed()
t.eq("... another word deletes nothing", left("first"), { true, true, true })
press_d("first")
keys("e")
type_word("delete")
deleted()
t.eq("... `delete` does", left("first"), { false, false, false })

lua([[_G.configure("permanent", "auto")]])
project("forced")
press_d("forced")
keys("y")
wait(
  [[_G.dialog_open() and _G.flat():find("for good?", 1, true) ~= nil]],
  'the typed question of "auto"'
)
t.eq(
  '"auto", permanent: the yes is followed by the typed question, with the number',
  { lua([[return _G.flat():find("and 2 asset(s)", 1, true) ~= nil]]), left("forced") },
  { true, { true, true, true } }
)
type_word("delete")
deleted()
t.eq("... then all go", left("forced"), { false, false, false })

-- the references picked by hand, the assets not asked about
project("picked")
t.put("picked/index.md", { "[doc](Test.md)" })
press_d("picked")
keys("i")
wait([[vim.bo.buftype == "quickfix"]], "the references")
keys(":Filetree mdrefs confirm<CR>")
wait(
  [[_G.dialog_open() and _G.flat():find("for good?", 1, true) ~= nil]],
  "typed after the references"
)
t.eq("after the reference picker: typed too", left("picked"), { true, true, true })
type_word("delete")
deleted()
t.eq("... then all go", left("picked"), { false, false, false })

lua([[_G.configure("permanent", "ask")]])
project("alone")
open_list("alone")
past_grace()
keys("<CR>")
keys("j<CR>")
on("Delete file only, permanently")
keys("<CR>")
no_typing("permanent, nothing ticked")
deleted()
t.eq("... the one file goes", left("alone"), { false, true, true })

lua([[_G.configure("permanent", "ask", true)]])
project("dry")
press_d("dry")
keys("e")
no_typing("dry run, first dialog")
open_list("dry")
past_grace()
on("Delete file")
keys("<CR>")
no_typing("dry run, list")
t.eq("... and nothing is deleted", left("dry"), { true, true, true })
lua([[_G.configure("trash", "ask")]])

-- ── only kept assets, no reference: the yes/no says that they stay ────────────
project("stays", { "c.png" })
t.put("stays/other.md", { "![c](assets/c.png)" })
press_d("stays")
t.eq(
  "one linked from elsewhere",
  lua([[return _G.flat():find("(1 asset stays: referenced elsewhere)", 1, true) ~= nil]]),
  true
)
project("open", { "c.png", "d.png" })
t.put("open/other.md", { "see assets/c.png and assets/d.png" })
press_d("open")
t.eq(
  "two named where no link can be followed",
  lua([[return _G.flat():find("(2 assets stay: not proven unused)", 1, true) ~= nil]]),
  true
)
project("both", { "c.png", "d.png" })
t.put("both/other.md", { "![c](assets/c.png)", "see assets/d.png" })
press_d("both")
t.eq(
  "one of each",
  lua(
    [[return _G.flat():find("(2 assets stay: referenced elsewhere or not proven unused)", 1, true) ~= nil]]
  ),
  true
)

-- ── left for another window: a cancel ─────────────────────────────────────────
project("away")
open_list("away")
past_grace()
on("Trash file")
lua("vim.api.nvim_set_current_win(_G.tree)")
vim.wait(300)
t.eq(
  "leaving the list closes it and deletes nothing",
  { lua("return _G.floats()"), left("away") },
  { 0, { true, true, true } }
)

-- ── a double click counts on a row of the list only ───────────────────────────
lua("vim.o.mouse = 'a'; vim.o.laststatus = 2")
local function double_click(row, col)
  vim.wait(600) -- not the third click of the last one
  for _ = 1, 2 do
    vim.rpcrequest(child, "nvim_input_mouse", "left", "press", "", 0, row, col)
    vim.rpcrequest(child, "nvim_input_mouse", "left", "release", "", 0, row, col)
  end
  vim.wait(300)
end
project("mouse")
open_list("mouse")
past_grace()
on("Trash file")
local at = lua("return vim.api.nvim_win_get_config(0)")
for _, spot in ipairs({
  { "the command line", 29, 0 },
  { "the status line", 28, 5 },
  { "the border", at.row, at.col + 3 },
}) do
  double_click(spot[2], spot[3])
  t.eq(
    "double click on " .. spot[1] .. " with the cursor on the confirm row: nothing",
    { lua("return _G.list_open()"), left("mouse") },
    { true, { true, true, true } }
  )
end
double_click(at.row + 2, at.col + 4)
t.eq("double click on an asset unticks it", lua("return _G.here()"), "  [ ] assets/b.png")
double_click(at.row + 4, at.col + 4)
deleted()
t.eq("double click on the confirm row takes it", left("mouse"), { false, false, true })

-- ── resized while open ────────────────────────────────────────────────────────
local long = string.rep("n", 70)
project("resize", { long .. "-one.png", long .. "-two.png", "a.png" })
open_list("resize")
past_grace()
keys("j<CR>") -- the second long one unticked
keys("j")
t.eq("on the third asset", lua("return _G.here()"), "  [x] assets/a.png")
vim.rpcrequest(child, "nvim_ui_try_resize", 44, 24)
vim.wait(300)
t.eq(
  "narrower: no line is wider than the window",
  lua([[local width, out = vim.api.nvim_win_get_width(0), 0
    for _, l in ipairs(_G.lines()) do
      if vim.fn.strdisplaywidth(l) > width then out = out + 1 end
    end
    return out]]),
  0
)
t.eq(
  "... both endings can be read",
  lua([[local joined = _G.text():gsub("\n%s+", "")
    return { joined:find("-one.png", 1, true) ~= nil, joined:find("-two.png", 1, true) ~= nil }]]),
  { true, true }
)
t.eq("... the cursor stayed on its row", lua("return _G.here()"), "  [x] assets/a.png")
keys("<CR>")
t.eq("... and <CR> takes that row", lua("return _G.here()"), "  [ ] assets/a.png")
keys("<CR>")
on("Trash file")
t.eq("... the ticks are kept", lua("return _G.here()"), "  Trash file + 2 asset(s)")
keys("<CR>")
deleted()
t.eq("... and only the ticked ones go", {
  there("resize/assets/" .. long .. "-one.png"),
  there("resize/assets/" .. long .. "-two.png"),
  there("resize/assets/a.png"),
}, { false, true, false })
vim.rpcrequest(child, "nvim_ui_try_resize", 110, 30)
vim.wait(200)

-- ── exactly one answer ────────────────────────────────────────────────────────
---Open the list alone, `n` assets in it; what it answers lands in `_G.outcome`.
local function list_alone(n)
  lua(
    [[local n = ...
    local picker = require("filetree.features.fileops.trash.asset_picker")
    local dir = vim.fn.getcwd() .. "/nowhere"
    local assets = {}
    for i = 1, n do
      assets[i] = { resolved = dir .. ("/assets/a%02d.png"):format(i) }
    end
    _G.outcome = {}
    vim.api.nvim_set_current_win(_G.tree)
    picker.open({
      doc = dir .. "/Test.md",
      assets = assets,
      kept = {},
      permanent = false,
      on_confirm = function(chosen) _G.outcome[#_G.outcome + 1] = #chosen end,
      on_back = function() _G.outcome[#_G.outcome + 1] = "back" end,
      on_cancel = function() _G.outcome[#_G.outcome + 1] = "cancel" end,
    })]],
    n
  )
  past_grace()
end

-- closing the window from the confirm row leaves it, too: that must not count as a cancel besides
for _, way in ipairs({
  { "<CR> on the confirm row", "Trash file", "<CR>", { 2 } },
  { "<CR> on Back", "Back", "<CR>", { "back" } },
  { "<Esc>", nil, "<Esc>", { "back" } },
}) do
  list_alone(2)
  if way[2] then on(way[2]) end
  keys(way[3])
  vim.wait(300)
  t.eq(way[1] .. ": one answer and no more", lua("return _G.outcome"), way[4])
end

-- ── a long list says what has not been on the screen ──────────────────────────
local function footer()
  return lua([[local out = {}
    for _, chunk in ipairs(vim.api.nvim_win_get_config(0).footer or {}) do out[#out + 1] = chunk[1] end
    return vim.trim(table.concat(out))]])
end

list_alone(3)
t.eq("a list that fits says nothing", footer(), "")
lua("vim.cmd('close!')")
vim.wait(200)

list_alone(80)
local high = lua("return vim.api.nvim_win_get_height(0)")
assert(high > 10 and high < 40, "window height " .. high)
t.eq("at the top: the rest is below", footer(), ("%d more below"):format(80 - high))
keys("G")
vim.wait(200)
-- the bottom shows the last assets and the three lines under them, the first window the top ones
local between = 80 - high - (high - 3)
t.eq("`G` jumps over rows: they are above, unseen", footer(), ("%d more above"):format(between))
keys("gg")
vim.wait(200)
t.eq("... and below, seen from the top", footer(), ("%d more below"):format(between))
t.eq(
  "the title and the count on the confirm row stay",
  { lua("return vim.trim(_G.title())"), lua("return _G.lines()[82]") },
  { "Trash Test.md: 80 assets", "  Trash file + 80 asset(s)" }
)
local half
for _ = 1, 85 do
  keys("j")
  if not half and lua("return vim.fn.line('.')") >= 45 then half = footer() end
  if lua("return _G.here()") == "  Back" then break end
end
t.eq("on the way down the number falls", tonumber(half:match("^(%d+) more below")) < between, true)
t.eq("every row has been there: nothing is said", footer(), "")
lua("vim.cmd('close!')")
vim.wait(200)

-- an unticked row is not deleted, so it is not counted
list_alone(80)
keys("<CR>")
t.eq(
  "a tick taken on a visible row changes nothing below",
  footer(),
  ("%d more below"):format(80 - high)
)
lua("vim.cmd('close!')")
vim.wait(200)

-- ── names and long lists (the list alone, nothing is deleted) ─────────────────
lua([[
  local picker = require("filetree.features.fileops.trash.asset_picker")
  local dir = vim.fn.getcwd() .. "/nowhere"
  local assets, kept = {}, {}
  for i = 1, 30 do
    assets[i] = { resolved = dir .. ("/assets/a%02d.png"):format(i) }
  end
  assets[31] = { resolved = dir .. "/assets/new\nline\tand\27esc.png" }
  assets[32] = { resolved = dir .. "/assets/" .. string.rep("long-", 30) .. "end.png" }
  for i = 1, 60 do
    kept[i] = { resolved = dir .. ("/assets/k%02d.png"):format(i), referenced_by = {} }
    kept[i].keep_reason = "folder private/ unreadable"
  end
  kept[1].referenced_by = vim.tbl_map(function(n) return dir .. "/n" .. n .. ".md" end, { 1, 2, 3, 4, 5 })
  _G.outcome = {}
  picker.open({
    doc = dir .. "/Test.md",
    assets = assets,
    kept = kept,
    permanent = false,
    on_confirm = function(chosen) _G.outcome[#_G.outcome + 1] = #chosen end,
    on_back = function() _G.outcome[#_G.outcome + 1] = "back" end,
    on_cancel = function() _G.outcome[#_G.outcome + 1] = "cancel" end,
  })
]])
t.eq(
  "a name with line break, tab and escape is one readable line",
  lua([[return _G.text():find("[x] assets/new?line?and?esc.png", 1, true) ~= nil]]),
  true
)
t.eq(
  "a long name is wrapped, its end is there",
  lua([[local joined = _G.text():gsub("\n%s+", "")
    return joined:find(string.rep("long-", 30) .. "end.png", 1, true) ~= nil]]),
  true
)
t.eq(
  "many referrers are counted",
  lua(
    [[return _G.text():find("kept: referenced by n1.md, n2.md, n3.md and 2 more", 1, true) ~= nil]]
  ),
  true
)
t.eq(
  "an unsure one says so",
  lua(
    [[return _G.text():find("k02.png   kept: unsure, folder private/ unreadable", 1, true) ~= nil]]
  ),
  true
)
past_grace()
-- every line of the list comes into the window on the way down, and the two last rows are reached
lua([[_G.seen = {}
  vim.api.nvim_create_autocmd("CursorMoved", { buffer = 0, callback = function()
    for l = vim.fn.line("w0"), vim.fn.line("w$") do _G.seen[l] = true end
  end })
  for l = vim.fn.line("w0"), vim.fn.line("w$") do _G.seen[l] = true end]])
local reached = {}
for _ = 1, 60 do
  keys("j")
  local line = lua("return vim.trim(_G.here())")
  reached[line] = true
  if line == "Back" then break end
end
t.eq(
  "`j` reaches the two last rows",
  { reached["Trash file + 32 asset(s)"], reached["Back"] },
  { true, true }
)
t.eq(
  "... and shows every line on the way",
  lua([[local missing = 0
    for l = 1, vim.api.nvim_buf_line_count(0) do
      if not _G.seen[l] then missing = missing + 1 end
    end
    return missing]]),
  0
)
keys("k")
keys("k")
for _ = 1, 60 do
  keys("k")
end
t.eq("`k` leads back to the top", lua("return vim.fn.line('.')"), 1)
keys("G")
t.eq("`G` goes to the last row", lua("return _G.here()"), "  Back")
lua("vim.cmd('close!')")
vim.wait(300)
t.eq("closed from outside: one answer, a cancel", lua("return _G.outcome"), { "cancel" })

vim.fn.jobstop(child)
t.finish("trash_asset_picker_spec")
