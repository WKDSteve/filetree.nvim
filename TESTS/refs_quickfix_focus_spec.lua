-- TESTS/refs_quickfix_focus_spec.lua -- a pick in the quickfix list ends: the cursor goes back to the window the list
-- was opened from. Neovim 0.12 does that itself, 0.11 went to the file beside the tree. Who has gone to another window
-- or tab meanwhile stays there.
--
--   nvim --clean --headless -u NONE -l TESTS/refs_quickfix_focus_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

local api = vim.api
local refs_picker = require("filetree.util.refs_picker")
t.put("a.md", { "a" })

local names, answered

---Two windows, the narrow one at `side`, and a pick that is started from the window `from`.
---@param side string
---@param from "tree"|"file"
local function pick(side, from)
  vim.cmd("silent! tabonly | silent! only | enew")
  local wins = { file = api.nvim_get_current_win() }
  vim.cmd(side .. " 20vnew")
  wins.tree = api.nvim_get_current_win()
  api.nvim_set_current_win(wins[from])
  names, answered = { [wins.tree] = "tree", [wins.file] = "file" }, nil
  local function answer(how)
    return function()
      answered = how .. " in " .. (names[api.nvim_get_current_win()] or "another window")
    end
  end
  refs_picker.pick(
    { { file = t.path("a.md"), line = 1, display = "a" } },
    { prefer = "quickfix" },
    answer("confirmed"),
    answer("cancelled")
  )
  names[api.nvim_get_current_win()] = "list"
  return wins
end

---Where the caller is told, and where the cursor is after that.
local function outcome()
  vim.wait(2000, function()
    return answered ~= nil
  end, 5)
  return { answered, names[api.nvim_get_current_win()] or "another window" }
end

local ends = {
  { "cancel", refs_picker.qf_cancel, "cancelled in " },
  { "confirm", refs_picker.qf_confirm, "confirmed in " },
  {
    ":q",
    function()
      vim.cmd.quit()
    end,
    "cancelled in ",
  },
}

for _, way in ipairs(ends) do
  local name, finish, told = way[1], way[2], way[3]
  for _, side in ipairs({ "topleft", "botright" }) do
    for _, from in ipairs({ "tree", "file" }) do
      local what = ("%s, tree %s, opened from the %s: "):format(name, side, from)
      local other = from == "tree" and "file" or "tree"

      pick(side, from)
      t.eq(what .. "the list has the cursor", names[api.nvim_get_current_win()], "list")
      finish()
      t.eq(what .. "back to it", outcome(), { told .. from, from })

      -- through another window and back into the list: still the one it was opened from, as on 0.12
      local wins = pick(side, from)
      local listed = api.nvim_get_current_win()
      api.nvim_set_current_win(wins[other])
      api.nvim_set_current_win(listed)
      finish()
      t.eq(what .. "after a look elsewhere", outcome(), { told .. from, from })

      if name ~= ":q" then
        wins = pick(side, from)
        api.nvim_set_current_win(wins[other])
        finish()
        t.eq(what .. "the cursor is elsewhere and stays", outcome(), { told .. other, other })
      end
    end
  end
end

for _, from in ipairs({ "tree", "file" }) do
  local other = from == "tree" and "file" or "tree"

  -- the list is closed from another window
  local wins = pick("topleft", from)
  local listed = api.nvim_get_current_win()
  api.nvim_set_current_win(wins[other])
  api.nvim_win_close(listed, true)
  t.eq("closed from the " .. other, outcome(), { "cancelled in " .. other, other })

  -- closed, and on to another window in one go
  wins = pick("topleft", from)
  vim.cmd.quit()
  local landed = api.nvim_get_current_win()
  local on = landed == wins.tree and "file" or "tree"
  api.nvim_set_current_win(wins[on])
  t.eq("closed and on to another window", outcome(), { "cancelled in " .. on, on })

  -- another tab
  pick("topleft", from)
  vim.cmd.tabnew()
  names[api.nvim_get_current_win()] = "tab"
  refs_picker.qf_cancel()
  t.eq("from another tab", outcome(), { "cancelled in tab", "tab" })
end

-- the window it was opened from is gone: nothing to go back to, and no error
local wins = pick("topleft", "tree")
api.nvim_win_close(wins.tree, true)
refs_picker.qf_cancel()
t.eq("that window is gone", outcome(), { "cancelled in file", "file" })

vim.cmd("silent! tabonly | silent! only")
vim.cmd.cd("/")
t.finish("refs_quickfix_focus_spec")
