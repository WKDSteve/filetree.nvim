-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil
-- TESTS/named_pipe_spec.lua -- a named pipe in the tree: opening or previewing it would hold Neovim until something
-- writes to it. Every way runs in a child that is ended after a while, this process would hang as well.
--
--   nvim --clean --headless -u NONE -l TESTS/named_pipe_spec.lua

local this = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")
local t = dofile(vim.fs.dirname(this) .. "/fake_tree.lua")

---@type table<string, fun(pipe: string): any>
local ways = {
  ["open_variants"] = function()
    local variants = require("filetree.features.fileops.open_variants")
    variants.setup({ enabled = true }, t.adapter)
    variants.open_split()
    variants.open_vsplit()
    variants.open_tabnew()
    return { #vim.api.nvim_list_wins(), #vim.api.nvim_list_tabpages() }
  end,
  ["open_replace"] = function()
    local replace = require("filetree.features.fileops.open_replace")
    replace.setup({ enabled = true }, t.adapter)
    replace.open_replace()
  end,
  ["native"] = function(pipe)
    local view = { position = "left", win = -1, buf = -1 }
    function view.is_open()
      return false
    end
    local native = require("filetree.native")
    return { native.open_path(view, pipe), (native.open_node(view, { path = pipe })) }
  end,
  ["preview float"] = function()
    local preview = require("filetree.features.ui.preview")
    preview.setup({ enabled = true, mode = "float" }, t.adapter)
    preview.toggle()
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_config(win).relative ~= "" then
        return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
      end
    end
  end,
  ["preview buffer"] = function()
    vim.cmd("vsplit")
    local preview = require("filetree.features.ui.preview")
    preview.setup({ enabled = true, mode = "buffer" }, t.adapter)
    preview.toggle()
  end,
}

local way = vim.env.FILETREE_PIPE_WAY
if way then
  local pipe = vim.env.FILETREE_PIPE
  t.node = { path = pipe, name = "p", type = "file" }
  local result = ways[way](pipe)
  io.stdout:write(vim.json.encode({ result = result, said = t.said }))
  vim.cmd("qa!")
end

if vim.fn.executable("mkfifo") == 0 then
  print("  skip no mkfifo here")
  t.finish("named_pipe_spec")
end
local pipe = t.path("p")
vim.fn.system({ "mkfifo", pipe })

local opened = "Not opened, it is a named pipe: " .. pipe
---@type { [1]: string, [2]: any, [3]: string }[]  the way, what it answers, what it says
local wanted = {
  { "open_variants", { 1, 1 }, opened },
  { "open_replace", nil, opened },
  { "native", { false, false }, opened },
  { "preview float", { "(no regular file: fifo)" }, "" },
  { "preview buffer", nil, "preview skipped: p is no regular file" },
}
for _, want in ipairs(wanted) do
  local res = vim
    .system(
      { vim.v.progpath, "--clean", "--headless", "-u", "NONE", "-l", this },
      { env = { FILETREE_PIPE_WAY = want[1], FILETREE_PIPE = pipe }, timeout = 8000, text = true }
    )
    :wait()
  local ok, got = pcall(vim.json.decode, res.stdout or "")
  got = ok and type(got) == "table" and got or { said = {} }
  t.eq(want[1] .. ": does not wait for a writer", { res.code, res.signal }, { 0, 0 })
  t.eq(want[1] .. ": the answer", got.result, want[2])
  t.eq(
    want[1] .. ": what is said",
    table.concat(got.said, "|"):find(want[3], 1, true) ~= nil and ok,
    true
  )
end

t.finish("named_pipe_spec")
