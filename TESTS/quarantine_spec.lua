---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- quarantine_spec.lua -- headless test: a broken session store or template order file is copied aside
-- before it is rewritten, every broken version to a file of its own.
--
-- Usage (from the repo root):
--   nvim --clean --headless -u NONE -l TESTS/quarantine_spec.lua
--
-- Exit 0 = all passed, 1 = a check failed.

local this = debug.getinfo(1, "S").source:sub(2)
local root_dir = vim.fn.fnamemodify(this, ":p:h:h")
vim.opt.rtp:prepend(root_dir)

local lib_candidates = {}
for _, env in ipairs({ "FILETREE_LIB_NVIM", "LIB_NVIM_PATH" }) do
  local v = vim.env[env]
  if v and v ~= "" then lib_candidates[#lib_candidates + 1] = v end
end
lib_candidates[#lib_candidates + 1] = vim.fn.fnamemodify(root_dir, ":h") .. "/lib.nvim"
lib_candidates[#lib_candidates + 1] = vim.fn.stdpath("data") .. "/lazy/lib.nvim"
for _, candidate in ipairs(lib_candidates) do
  if vim.fn.isdirectory(candidate .. "/lua/lib") == 1 then
    vim.opt.rtp:prepend(candidate)
    break
  end
end

local ui_candidates = {}
for _, env in ipairs({ "FILETREE_UI_NVIM", "UI_NVIM_PATH" }) do
  local v = vim.env[env]
  if v and v ~= "" then ui_candidates[#ui_candidates + 1] = v end
end
ui_candidates[#ui_candidates + 1] = vim.fn.fnamemodify(root_dir, ":h") .. "/ui.nvim"
ui_candidates[#ui_candidates + 1] = vim.fn.stdpath("data") .. "/lazy/ui.nvim"
for _, candidate in ipairs(ui_candidates) do
  if vim.fn.isdirectory(candidate .. "/lua/ui") == 1 then
    vim.opt.rtp:prepend(candidate)
    break
  end
end

local failures = 0
local function check(name, cond, detail)
  if cond then
    print("PASS  " .. name)
  else
    failures = failures + 1
    print("FAIL  " .. name .. (detail and ("  -> " .. tostring(detail)) or ""))
  end
end

local function write(path, bytes)
  local fh = assert(io.open(path, "wb"))
  fh:write(bytes)
  fh:close()
end

local function read(path)
  local fh = io.open(path, "rb")
  if not fh then return nil end
  local bytes = fh:read("*a")
  fh:close()
  return bytes
end

---Run `fn` as if lib.nvim were too old to have `fs.quarantine`.
local function without_quarantine(fn)
  local name = "lib.nvim.fs.quarantine"
  local loaded, preload = package.loaded[name], package.preload[name]
  package.loaded[name] = nil
  -- lib.nvim.fs.may_replace holds its own reference to it, so that one has to be loaded anew
  local dependent = "lib.nvim.fs.may_replace"
  local kept = package.loaded[dependent]
  package.loaded[dependent] = nil
  package.preload[name] = function()
    error("not there")
  end
  local ok, err = pcall(fn)
  package.loaded[name], package.preload[name] = loaded, preload
  package.loaded[dependent] = kept
  assert(ok, err)
end

---Run `fn` with `require("lib.nvim.fs.may_replace")` answering `module`, or failing when it is nil (an older
---lib.nvim).
local function with_lib_may_replace(module, fn)
  local name = "lib.nvim.fs.may_replace"
  local loaded, preload = package.loaded[name], package.preload[name]
  package.loaded[name] = nil
  package.preload[name] = function()
    if module then return module end
    error("not there")
  end
  local ok, err = pcall(fn)
  package.loaded[name], package.preload[name] = loaded, preload
  assert(ok, err)
end

vim.notify = function() end

local data_dir = vim.fn.tempname()
vim.fn.mkdir(data_dir .. "/filetree", "p")
vim.fn.mkdir(data_dir .. "/templates", "p")
local real_stdpath = vim.fn.stdpath
vim.fn.stdpath = function(what)
  if what == "data" then return data_dir end
  return real_stdpath(what)
end

local adapter = {
  name = "stub",
  get_winid = function()
    return -1
  end,
  get_expanded_paths = function()
    return {}
  end,
}

-- Session store ------------------------------------------------------------------------------
local session = require("filetree.features.org.session")
local cfg = { enabled = true, auto_save = false, auto_restore = false, max_sessions = 10 }
local store = data_dir .. "/filetree/sessions.json"

write(store, "{ broken one")
session.setup(cfg, adapter)
session.save()
write(store, "{ broken two")
session.save()
check("session: the first version is still there", read(store .. ".corrupt") == "{ broken one")
check(
  "session: the second one has a file of its own",
  read(store .. ".corrupt.2") == "{ broken two"
)

without_quarantine(function()
  write(store, "{ broken three")
  session.save()
  check(
    "session: without a copy the file stays as it is",
    read(store) == "{ broken three",
    read(store)
  )
end)

-- a non-empty list is not a session store, whether found on loading or left by someone else later
local loaded_list = '["/a","/b"]'
write(store, loaded_list)
session.setup(cfg, adapter)
session.save()
check(
  "session: a list found on loading is copied aside",
  read(store .. ".corrupt.3") == loaded_list
)
check("session: and the store is a map again", (read(store) or ""):sub(1, 1) == "{", read(store))
local later_list = '[{"adapter":"stub"}]'
write(store, later_list)
session.save()
check("session: a list met on saving is copied aside", read(store .. ".corrupt.4") == later_list)
write(store, "[]")
session.save()
check("session: an empty list holds nothing to copy", read(store .. ".corrupt.5") == nil)

-- Template order -----------------------------------------------------------------------------
local templates = require("filetree.features.fileops.create_from_template")
local tdir = data_dir .. "/templates"
write(tdir .. "/a.txt", "a")
write(tdir .. "/b.txt", "b")
templates.setup({ enabled = true, template_dir = tdir }, adapter)
local order = tdir .. "/.order.json"

write(order, "{ broken one")
templates.move("b.txt", -1)
write(order, "{ broken two")
templates.move("b.txt", -1)
check("order: the first version is still there", read(order .. ".corrupt") == "{ broken one")
check("order: the second one has a file of its own", read(order .. ".corrupt.2") == "{ broken two")

without_quarantine(function()
  write(order, "{ broken three")
  templates.move("b.txt", -1)
  check(
    "order: without a copy the file stays as it is",
    read(order) == "{ broken three",
    read(order)
  )
end)

-- valid data is not copied aside, unreadable data is not replaced ---------------------------
for _, path in ipairs({ store, order }) do
  vim.fn.delete(path .. ".corrupt")
  vim.fn.delete(path .. ".corrupt.2")
end

write(store, '\239\187\191{"/other/project":{"adapter":"stub","saved_at":1,"expanded":{}}}')
session.save()
check("session: no copy of valid data with a BOM", read(store .. ".corrupt") == nil)

local valid = '{"/other/project":{"adapter":"stub","saved_at":1,"expanded":{}}}'
write(store, valid)
local real_readfile = vim.fn.readfile
vim.fn.readfile = function(name, ...)
  if name:gsub("\\", "/") == store:gsub("\\", "/") then error("E484: locked") end
  return real_readfile(name, ...)
end
local ran = pcall(session.save)
vim.fn.readfile = real_readfile
check("session: an unreadable store is not replaced", ran and read(store) == valid, read(store))

do
  local said = {}
  vim.notify = function(message)
    said[#said + 1] = tostring(message)
  end
  local name = "lib.nvim.fs.write.atomic"
  local loaded = package.loaded[name]
  package.loaded[name] = function()
    return false, "disk full"
  end
  session.clear_all()
  package.loaded[name] = loaded
  vim.wait(200)
  local text = table.concat(said, "\n")
  check(
    "session: a failed write is not reported as cleared",
    not text:find("All sessions cleared", 1, true) and text:find("disk full", 1, true) ~= nil,
    text
  )
  vim.notify = function() end
end

local json = require("lib.nvim.fs.json")
local custom = '{"order":["b.txt","a.txt"]}'
write(order, custom)
local real_read = json.read
json.read = function()
  return nil, "read failed: locked"
end
local moved_ok, moved = pcall(templates.move, "a.txt", -1)
json.read = real_read
check(
  "order: an unreadable order file is not replaced",
  moved_ok and read(order) == custom,
  read(order)
)
check("order: and the move is not reported as done", moved ~= true, moved)

-- lib.nvim.fs.may_replace decides; an older lib.nvim copies nothing, so a broken file stays --------
for _, case in ipairs({
  { name = "session", path = store, valid = valid, write = session.save },
  {
    name = "order",
    path = order,
    valid = custom,
    write = function()
      templates.move("b.txt", 1)
    end,
  },
}) do
  write(case.path, case.valid)
  with_lib_may_replace(function()
    return false, nil, "lib says no"
  end, case.write)
  check(
    case.name .. ": lib.nvim.fs.may_replace is asked and obeyed",
    read(case.path) == case.valid,
    read(case.path)
  )
  with_lib_may_replace(nil, function()
    vim.fn.delete(case.path .. ".corrupt")
    write(case.path, "{ broken four")
    case.write()
    check(
      case.name .. ": an older lib.nvim leaves a broken file as it is",
      read(case.path) == "{ broken four",
      read(case.path)
    )
    check(case.name .. ": and makes no copy", read(case.path .. ".corrupt") == nil)
    write(case.path, case.valid)
    case.write()
    check(
      case.name .. ": and still saves a healthy one",
      read(case.path) ~= case.valid,
      read(case.path)
    )
    -- a refusal for another reason names that reason, not the older lib.nvim
    local may_replace = require("filetree.util.may_replace")
    local real_stat = vim.uv.fs_stat
    vim.uv.fs_stat = function(p, ...)
      local stat, err, code = real_stat(p, ...)
      if stat and p == case.path then stat.size = stat.size + 1 end
      return stat, err, code
    end
    local called, safe, _, why = pcall(may_replace, case.path, function()
      return true
    end)
    vim.uv.fs_stat = real_stat
    check(
      case.name .. ": a short read is refused and says so",
      called and safe == false and tostring(why):find("short read", 1, true) ~= nil,
      why
    )
  end)
end

vim.fn.stdpath = real_stdpath
vim.fn.delete(data_dir, "rf")
if failures > 0 then
  print(("%d failed"):format(failures))
  os.exit(1)
end
print("all passed")
os.exit(0)
