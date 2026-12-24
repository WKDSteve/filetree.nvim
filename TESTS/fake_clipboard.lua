-- TESTS/fake_clipboard.lua -- `+` and `*` as two stores in this process.
--
-- Not a spec (no `_spec` in the name). The script specs document a direct
-- `nvim --headless -u NONE -l TESTS/<file>.lua`; without a `g:clipboard` that editor finds a clipboard tool on the
-- first register access and every `+` write of a spec lands on the clipboard of the machine. A script loads this
-- before anything touches a register:
--
--   dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_clipboard.lua")
--
-- The same provider testing.nvim installs in its children (`testing.child.clipboard`), so under the runner this does
-- nothing: `g:clipboard` is set already. An editor with a UI is the person's own and keeps its clipboard.

if vim.g.clipboard == nil and #vim.api.nvim_list_uis() == 0 then
  local store = { ["+"] = { {}, "v" }, ["*"] = { {}, "v" } }
  local copy, paste = {}, {}
  for _, reg in ipairs({ "+", "*" }) do
    copy[reg] = function(lines, regtype)
      store[reg] = { vim.deepcopy(lines), type(regtype) == "string" and regtype or "v" }
    end
    paste[reg] = function()
      return { vim.deepcopy(store[reg][1]), store[reg][2] }
    end
  end
  vim.g.clipboard =
    { name = "filetree-spec-fake-clipboard", copy = copy, paste = paste, cache_enabled = 0 }
end
