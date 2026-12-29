-- lock_hint_callsites_spec.lua -- a move that fails with EBUSY is explained in every fileops
-- failure path: move, rename_batch and copy_move (smart_rename is covered by lock_hint_spec).
-- `mutate.move` is faked to fail with EBUSY and `lock_hint.explain` records what it is asked;
-- each path must hand its source to `explain` and show the explained text in its error.
--
-- Usage (from the repo root): nvim --clean --headless -u NONE -l TESTS/lock_hint_callsites_spec.lua

---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field

-- never the Neovim folders of the person, also when started directly (TESTS/own_dirs.lua)
dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/own_dirs.lua")

local this = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(this, ":p:h:h")
vim.opt.rtp:prepend(root)
for _, env in ipairs({ "FILETREE_LIB_NVIM", "LIB_NVIM_PATH", "LIB_NVIM_DIR" }) do
  local v = vim.env[env]
  if v and v ~= "" then vim.opt.rtp:prepend(v) end
end
vim.opt.rtp:prepend(vim.fn.fnamemodify(root, ":h") .. "/lib.nvim")
for _, env in ipairs({ "FILETREE_UI_NVIM", "UI_NVIM_PATH" }) do
  local v = vim.env[env]
  if v and v ~= "" then vim.opt.rtp:prepend(v) end
end
vim.opt.rtp:prepend(vim.fn.fnamemodify(root, ":h") .. "/ui.nvim")
vim.g.lib_nvim_deps_disable_first_run = true

local passed, failed = 0, 0
local function check(name, ok, detail)
  if ok then
    passed = passed + 1
    print("  ok   " .. name)
  else
    failed = failed + 1
    print(("  FAIL %s  %s"):format(name, detail and vim.inspect(detail) or ""))
  end
end

local tmp_root = vim.env.TEMP or vim.env.TMPDIR or vim.env.TMP or "/tmp"
tmp_root = (vim.uv.fs_realpath(tmp_root) or tmp_root):gsub("\\", "/")

local BUSY = "EBUSY: resource busy or locked"
local mutate = require("filetree.util.mutate")
local hint = require("filetree.util.lock_hint")
local orig_move, orig_explain, orig_notify = mutate.move, hint.explain, vim.notify

local asked, errors
mutate.move = function()
  return false, BUSY
end
hint.explain = function(err, src, cb)
  asked[#asked + 1] = { err = err, src = src }
  cb(tostring(err) .. " — held by HOLDER (PID 7)")
end
vim.notify = function(msg, level)
  if level == vim.log.levels.ERROR then errors[#errors + 1] = tostring(msg) end
end

local function reset()
  asked, errors = {}, {}
end

local function stub_adapter(name, current)
  return setmetatable({
    name = name,
    is_available = function()
      return true
    end,
    get_current_node = function()
      return current()
    end,
    get_visible_nodes = function()
      return { current() }
    end,
    get_winid = function()
      return nil
    end,
    get_bufnr = function()
      return nil
    end,
    refresh = function()
      return true
    end,
  }, {
    __index = function()
      return function()
        return false
      end
    end,
  })
end

local function fixture(name)
  local dir = (tmp_root .. "/" .. name):gsub("\\", "/")
  vim.fn.delete(dir, "rf")
  vim.fn.mkdir(dir .. "/dest", "p")
  vim.fn.writefile({ "{}" }, dir .. "/.luarc.json")
  vim.fn.writefile({ "x" }, dir .. "/a.md")
  return dir
end

local function verdict(label, src)
  check(label .. ": explain asked for the source", #asked == 1 and asked[1].src == src, asked)
  check(label .. ": explain got the EBUSY", asked[1] and asked[1].err == BUSY, asked)
  check(
    label .. ": the error shows the explained text",
    #errors == 1 and errors[1]:find("held by HOLDER (PID 7)", 1, true) ~= nil,
    errors
  )
end

local ft = require("filetree")

-- ── move ────────────────────────────────────────────────────────────────────
do
  local dir = fixture("lock-hint-cs-move")
  local node = { path = dir .. "/a.md", type = "file" }
  ft.register_adapter(stub_adapter("lh-move", function()
    return node
  end))
  ft.setup({
    adapter = "lh-move",
    refs = { on_rename = "never" },
    features = { move = { enabled = true, use_safety = false, confirm = false } },
  })
  reset()
  ft.feature("move").move(dir .. "/dest")
  vim.wait(3000, function()
    return #errors > 0
  end, 20)
  verdict("move", dir .. "/a.md")
end

-- ── rename_batch ────────────────────────────────────────────────────────────
do
  local dir = fixture("lock-hint-cs-batch")
  local node = { path = dir .. "/a.md", type = "file" }
  ft.register_adapter(stub_adapter("lh-batch", function()
    return node
  end))
  ft.setup({
    adapter = "lh-batch",
    refs = { on_rename = "never" },
    features = { rename_batch = { enabled = true, use_safety = false } },
  })
  reset()
  ft.feature("rename_batch").open()
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(buf, 2, 3, false, { "a2.md" })
  vim.cmd("write")
  vim.wait(3000, function()
    return #errors > 0
  end, 20)
  verdict("rename_batch", dir .. "/a.md")
end

-- ── copy_move (cut + paste) ─────────────────────────────────────────────────
do
  local dir = fixture("lock-hint-cs-cm")
  local node = { path = dir .. "/a.md", type = "file" }
  ft.register_adapter(stub_adapter("lh-cm", function()
    return node
  end))
  ft.setup({
    adapter = "lh-cm",
    features = {
      copy_move = { enabled = true, confirm = false, use_safety = false },
      no_name_guard = { enabled = false },
    },
  })
  reset()
  local cm = ft.feature("copy_move")
  cm.stage_cut()
  node = { path = dir .. "/dest", type = "directory" }
  cm.paste()
  vim.wait(3000, function()
    return #errors > 0
  end, 20)
  verdict("copy_move", dir .. "/a.md")
end

mutate.move, hint.explain, vim.notify = orig_move, orig_explain, orig_notify
print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
