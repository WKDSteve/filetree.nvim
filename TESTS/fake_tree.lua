-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil
-- TESTS/fake_tree.lua -- what the small feature specs share: the runtimepath, a scratch folder, a stand-in
-- adapter whose cursor the spec sets, and the checks. Not a spec itself; loaded with `dofile`.
--
--   local t = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
--   t.put("a.txt", { "A" }); t.at("a.txt"); ...; t.eq("name", got, want); t.finish("my_spec")

-- never the Neovim folders of the person, also when started directly (TESTS/own_dirs.lua)
local own_dirs =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/own_dirs.lua")

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)
for _, dep in ipairs({ { "LIB_NVIM_DIR", "lib.nvim", "lib" }, { "UI_NVIM_DIR", "ui.nvim", "ui" } }) do
  for _, dir in ipairs({
    vim.env[dep[1]] or "",
    vim.fn.fnamemodify(root, ":h") .. "/" .. dep[2],
    own_dirs.data .. "/lazy/" .. dep[2],
  }) do
    if dir ~= "" and vim.fn.isdirectory(dir .. "/lua/" .. dep[3]) == 1 then
      vim.opt.rtp:prepend(vim.fs.normalize(dir))
      break
    end
  end
end

local T = { said = {}, answer = nil, node = nil, nodes = {} }

local work = vim.fn.tempname()
vim.fn.mkdir(work, "p")
T.work = vim.fs.normalize(assert(vim.uv.fs_realpath(work)))

vim.notify = function(msg)
  T.said[#T.said + 1] = tostring(msg)
end
-- every chooser of the features goes through this one module: answered with `T.answer`
package.loaded["filetree.util.confirm_choice"] = function(_, _, cb)
  cb(T.answer)
end

T.adapter = {
  name = "fake",
  filetypes = { "fake-tree" },
  get_current_node = function()
    return T.node
  end,
  get_visible_nodes = function()
    return T.nodes
  end,
  is_open = function()
    return false
  end,
  refresh = function() end,
}

function T.path(rel)
  return T.work .. "/" .. rel
end

---Write `lines` to `rel`, its folder included.
function T.put(rel, lines)
  vim.fn.mkdir(vim.fs.dirname(T.path(rel)), "p")
  vim.fn.writefile(lines, T.path(rel))
end

---The content of `rel` with its lines joined by `|`; nil when it is not there.
function T.cat(rel)
  local ok, lines = pcall(vim.fn.readfile, T.path(rel))
  return ok and table.concat(lines, "|") or nil
end

---The names in the folder `rel`, sorted.
function T.ls(rel)
  return vim.fn.readdir(T.path(rel))
end

function T.node_of(rel)
  local path = T.path(rel)
  return {
    path = path,
    name = vim.fs.basename(rel),
    type = vim.fn.isdirectory(path) == 1 and "directory" or "file",
  }
end

---Put the tree cursor on `rel`.
function T.at(rel)
  T.node = T.node_of(rel)
end

---Whether any message so far contains `text`.
function T.heard(text)
  return table.concat(T.said, "\n"):find(text, 1, true) ~= nil
end

local passed, failed = 0, 0
function T.eq(name, got, want)
  if vim.deep_equal(got, want) then
    passed = passed + 1
    print("  ok   " .. name)
  else
    failed = failed + 1
    print(("  FAIL %s  -- got %s, want %s"):format(name, vim.inspect(got), vim.inspect(want)))
  end
end

function T.finish(name)
  vim.fn.delete(T.work, "rf")
  print(("\nfiletree.nvim %s: %d passed, %d failed"):format(name, passed, failed))
  vim.cmd(failed > 0 and "cq" or "qa!")
end

return T
