-- TESTS/refs_project.lua -- what the specs of moved code share: a small project, a move with its references, and what
-- the files say afterwards. Not a spec itself; loaded with `dofile`.

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local t = dofile(here .. "/fake_tree.lua")

local P = { t = t, refs = require("filetree.refs") }

-- no ripgrep and no git: the walk finds the same files without starting a program
local real_executable = vim.fn.executable
vim.fn.executable = function(name)
  if name == "rg" or name == "git" then return 0 end
  return real_executable(name)
end

---@param opts table  on top of: moves are rewritten without a question
function P.setup(opts)
  P.refs.setup(
    vim.tbl_extend("force", { on_move = "auto", on_rename = "auto", scan = { root = "cwd" } }, opts)
  )
end

---A fresh project with `files` as the working directory.
---@param files table<string, string>
function P.project(files)
  vim.cmd.cd(vim.fn.fnameescape(t.work))
  vim.fn.delete(t.path("p"), "rf")
  for rel, text in pairs(files) do
    t.put("p/" .. rel, vim.split(text, "\n"))
  end
  vim.cmd.cd(vim.fn.fnameescape(t.path("p")))
  t.said = {}
end

---Move every `old` to its `new`, references included.
---@param pairs_ table<string, string>
---@param opts table|nil
function P.move(pairs_, opts)
  local moves, old = {}, {}
  for from, to in pairs(pairs_) do
    moves[t.path("p/" .. from)] = t.path("p/" .. to)
    old[#old + 1] = t.path("p/" .. from)
  end
  local done = false
  local handle = P.refs.prefetch(old, { op = "move" })
  -- like the features: nothing is moved before the search has its answer
  handle.await(function(result)
    for from, to in pairs(moves) do
      vim.fn.mkdir(vim.fs.dirname(to), "p")
      assert(vim.uv.fs_rename(from, to))
    end
    P.refs.handle_result(
      result,
      moves,
      vim.tbl_extend("force", { op = "move" }, opts or {}),
      function()
        done = true
      end
    )
  end)
  local function ended()
    return done
  end
  assert(vim.wait(10000, ended, 5), "the move did not end")
end

---@param rel string
---@return string
function P.cat(rel)
  local lines = vim.fn.readfile(t.path("p/" .. rel), "b") -- "b": a carriage return stays
  if lines[#lines] == "" then lines[#lines] = nil end
  return table.concat(lines, "\n")
end

function P.done()
  vim.fn.executable = real_executable
  vim.cmd.cd("/")
end

return P
