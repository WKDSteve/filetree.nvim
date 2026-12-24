-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil
-- TESTS/trash_question_keys_spec.lua -- the question "Delete for good?" of `d` opens whenever the trash program is
-- done, under hands that go on typing for the tree. Real keys in a child editor with a UI and the real dialog: no key
-- of the tree answers it, only `delete` typed in its second step does. The trash program is a stand-in that deletes.
--
--   nvim --clean --headless -u NONE -l TESTS/trash_question_keys_spec.lua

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
end
---Wait until `code` is true in the child.
local function wait(code)
  return vim.wait(5000, function()
    return lua("return " .. code)
  end, 10)
end
vim.rpcrequest(child, "nvim_ui_attach", 100, 30, { rgb = true })
vim.rpcrequest(child, "nvim_set_option_value", "runtimepath", vim.o.runtimepath, {})
for _, name in ipairs({ "a", "b", "c" }) do
  t.put("p/" .. name, { name })
end
lua(
  [[
    local dir = ...
    vim.notify = function() end
    vim.fn.chdir(dir)
    require("filetree").setup({
      adapter = "native",
      deps_popup = false,
      native = { watch = false },
      features = {
        session = { enabled = false },
        auto_reveal = { enabled = false },
        file_watcher = { enabled = false },
        git_status = { enabled = false },
        close_on_open = { enabled = false },
        trash = { enabled = true, confirm = false },
      },
    })
    local platform = require("filetree.features.fileops.trash.platform")
    local guard = require("filetree.features.fileops.trash.guard")
    guard.windows_side = function() return true end
    guard.drive_of = function() return "C" end
    _G.sent = 0
    platform.send = function(path, cb)
      _G.sent = _G.sent + 1
      vim.defer_fn(function()
        os.remove(path)
        cb({ ok = true })
      end, 50)
    end
    _G.dir = dir
    _G.adapter = require("filetree").adapter()
    _G.adapter.toggle_at("left", { dir = dir })
    _G.win = _G.adapter.get_winid()
    _G.floats = function()
      return #vim.tbl_filter(function(w)
        return vim.api.nvim_win_get_config(w).relative ~= ""
      end, vim.api.nvim_list_wins())
    end
  ]],
  t.path("p")
)
assert(wait("_G.adapter.get_node_line(_G.dir .. '/c') ~= nil"), "no tree")

---Back to the tree without a question, the cursor on `name`.
local function on(name)
  local quiet = 0
  for _ = 1, 200 do -- every `d` that went through has its own question, one after the other
    quiet = lua("return _G.floats() == 0 and vim.fn.mode() == 'n'") and quiet + 1 or 0
    if quiet == 3 then break end
    lua([[for _, w in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_config(w).relative ~= "" then vim.api.nvim_set_current_win(w) end
    end]])
    keys("<Esc>")
    vim.wait(100)
  end
  assert(lua("return _G.floats()") == 0, "a question is left open")
  lua(
    [[vim.api.nvim_set_current_win(_G.win)
      vim.api.nvim_win_set_cursor(_G.win, { _G.adapter.get_node_line(_G.dir .. "/" .. ...), 0 })
      _G.sent = 0]],
    name
  )
end
local whole = { "a", "b", "c" }
---Press `d` on `a`; answered once the question is there, or right away with `at_once`.
local function ask(at_once)
  on("a")
  keys("d")
  assert(wait("_G.sent > 0"), "`d` did nothing")
  if at_once then return end
  assert(wait("_G.floats() > 0"), "no question")
end
local function past_grace()
  vim.wait(550) -- lib's dialog ignores letters and digits for 500 ms
end

for _, typed in ipairs({ "d", "dd", "d<CR>", "2<CR>", "l<CR>d<CR>", "ejd2d<CR>" }) do
  ask()
  keys(typed)
  vim.wait(150)
  t.eq("typed as it opens, " .. typed .. ": nothing is deleted", t.ls("p"), whole)
  ask()
  past_grace()
  keys(typed)
  vim.wait(150)
  t.eq("typed later, " .. typed .. ": nothing is deleted", t.ls("p"), whole)
end

ask(true)
for _ = 1, 40 do
  keys("djd2")
  vim.wait(10)
end
keys("<CR>")
vim.wait(200)
on("a")
t.eq("typed on while it opens: nothing is deleted", t.ls("p"), whole)

ask()
keys("<Esc>")
t.eq("Esc closes it", wait("_G.floats() == 0"), true)
t.eq("... nothing is deleted", t.ls("p"), whole)
ask()
keys("<C-w>w")
vim.wait(200)
t.eq("the window left: nothing is deleted", t.ls("p"), whole)
ask()
lua("vim.cmd('close!')")
vim.wait(200)
t.eq("the question closed from outside: nothing is deleted", t.ls("p"), whole)
ask()
past_grace()
keys("e")
wait("vim.fn.mode() == 'i'")
keys("delete<Esc><Esc>")
vim.wait(200)
t.eq("typed, but left with Esc: nothing is deleted", t.ls("p"), whole)

ask()
past_grace()
keys("e")
t.eq("the second step", wait("vim.fn.mode() == 'i'"), true)
keys("delete<CR>")
vim.wait(5000, function()
  return #t.ls("p") == 2
end, 10)
t.eq("typed `delete`: this one is gone, no other", t.ls("p"), { "b", "c" })
vim.fn.jobstop(child)
t.finish("trash_question_keys_spec")
