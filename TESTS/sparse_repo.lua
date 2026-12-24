-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil
-- TESTS/sparse_repo.lua -- what the specs of a sparse checkout share: real, throwaway repositories, and the own
-- tree on them. Not a spec itself; loaded with `dofile`, after fake_tree.lua (handed in).
--
--   local r = dofile(dir .. "/sparse_repo.lua")(t)
--   r.repo("a", { ["keep/x"] = "X", ["gone/y"] = "Y" }); r.git("a", "sparse-checkout", "set", "--cone", "keep")

-- nothing of the machine: no config, no hooks, no signing, no GIT_DIR of an editor git started
for name in pairs(vim.fn.environ()) do
  if name:find("^GIT_") then vim.env[name] = nil end
end
vim.env.GIT_CONFIG_NOSYSTEM = "1"
vim.env.GIT_CONFIG_GLOBAL = vim.fn.has("win32") == 1 and "NUL" or "/dev/null"
vim.env.LC_ALL = "C"
for _, who in ipairs({ "AUTHOR", "COMMITTER" }) do
  vim.env["GIT_" .. who .. "_NAME"], vim.env["GIT_" .. who .. "_EMAIL"] =
    "spec", "spec@example.test"
end

return function(t)
  local R = {}

  ---Run git in the repository `rel`; raises when it fails. Returns its output.
  function R.git(rel, ...)
    local res = vim.system({ "git", ... }, { cwd = t.path(rel) }):wait()
    assert(res.code == 0, table.concat({ ... }, " ") .. ": " .. (res.stderr or ""))
    return res.stdout or ""
  end

  ---Write `text` as it is, without a line end.
  function R.write(rel, text)
    local path = t.path(rel)
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local file = assert(io.open(path, "wb"))
    file:write(text)
    file:close()
  end

  ---A repository `rel` with one commit of `files` (name -> content).
  function R.repo(rel, files)
    vim.fn.mkdir(t.path(rel), "p")
    R.git(rel, "init", "-q", "-b", "main")
    R.git(rel, "config", "core.autocrlf", "false")
    for name, text in pairs(files) do
      R.write(rel .. "/" .. name, text)
    end
    R.git(rel, "add", "-A")
    R.git(rel, "commit", "-q", "-m", "first")
  end

  ---filetree on its own tree. The badges ask git, too, and that is not what is counted here; and the tree
  ---stays open, whatever opens in a script nobody types in.
  function R.setup(native, features)
    native = vim.tbl_extend("force", { watch = false }, native or {})
    features = vim.tbl_extend(
      "force",
      { git_status = { enabled = false }, close_on_open = { enabled = false } },
      features or {}
    )
    require("filetree").setup({ adapter = "native", native = native, features = features })
  end

  ---Wait until `cond` holds; false after ten seconds.
  function R.wait(cond)
    return (vim.wait(10000, cond, 5))
  end

  ---The own tree on `rel`, in a window. Answers when it shows `row` (default: at once).
  function R.tree(rel, row)
    local native = require("filetree.native")
    local view = native.ensure(t.path(rel))
    if view.root ~= t.path(rel) then view:set_root(t.path(rel)) end
    if not view:is_open() then view:open("left") end
    if row then R.wait(function()
      return R.line(view, row) ~= nil
    end) end
    return view
  end

  ---The rows of a view without the root and git's own folder: indent, `~` for a hidden entry, name.
  function R.rows(view)
    local out = {}
    for line = 2, view.tree:count() do
      local row = view.tree:row(line)
      if not (row.id .. "/"):find("/.git/", 1, true) then
        out[#out + 1] = ("  "):rep(row.depth - 1)
          .. (row.node.kind == "hidden" and "~" or "")
          .. row.node.label
          .. (row.expandable and "/" or "")
      end
    end
    return out
  end

  ---The line of the row `R.rows` spells like this (without its indent).
  function R.line(view, text)
    for line = 2, view.tree:count() do
      local row = view.tree:row(line)
      local spelled = (row.node.kind == "hidden" and "~" or "")
        .. row.node.label
        .. (row.expandable and "/" or "")
      if spelled == text then return line end
    end
    return nil
  end

  ---Put the tree cursor on that row.
  function R.at(view, text)
    local line = R.line(view, text)
    assert(line, "no row " .. text .. " in " .. table.concat(R.rows(view), " | "))
    vim.api.nvim_set_current_win(view.win)
    vim.api.nvim_win_set_cursor(view.win, { line, 0 })
    return view.tree:row(line)
  end

  ---Press keys as a person would.
  function R.press(keys)
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "mx", false)
  end

  return R
end
