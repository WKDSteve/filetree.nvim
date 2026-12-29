-- TESTS/own_dirs_spec.lua -- a script that is started directly leaves the Neovim folders of the person alone.
--
-- filetree writes sessions.json and backups/ below stdpath("data"). scripts/test.sh runs in a sandbox, a plain
-- `nvim -l TESTS/<file>.lua` does not: TESTS/own_dirs.lua gives it throwaway folders. Checked here:
--   1. what own_dirs.lua sets, and that loading it again changes nothing
--   2. every script that loads `filetree` or `filetree.features` has own_dirs.lua before that
--   3. scripts started as a person starts them write nothing below "their" data folder (a throwaway one), and a
--      script without own_dirs.lua does, so the check can see it
--
--   nvim --clean --headless -u NONE -l TESTS/own_dirs_spec.lua

local here = vim.fs.normalize(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h"))
local root = vim.fs.dirname(here)
local before = vim.fs.normalize(vim.fn.stdpath("data") --[[@as string]])
local own_dirs = dofile(here .. "/own_dirs.lua")

local passed, failed = 0, 0
local function ok(name, cond, extra)
  if cond then
    passed = passed + 1
    print("  ok   " .. name)
  else
    failed = failed + 1
    print("  FAIL " .. name .. (extra and ("  -- " .. extra) or ""))
  end
end

-- ── 1. the folders ────────────────────────────────────────────────────────────

for _, name in ipairs({ "data", "state", "cache", "config" }) do
  local dir = vim.fs.normalize(vim.fn.stdpath(name) --[[@as string]])
  ok(name .. " is below the throwaway folder", vim.startswith(dir, own_dirs.root .. "/"), dir)
end
ok(
  "the folder from before is kept for finding plugins",
  package.loaded["TESTS.own_dirs"] == own_dirs
    and (own_dirs.data == before or vim.startswith(before, own_dirs.root .. "/")),
  own_dirs.data
)
local data = vim.fn.stdpath("data")
ok(
  "loading it again changes nothing",
  dofile(here .. "/own_dirs.lua") == own_dirs and vim.fn.stdpath("data") == data
)

-- ── 2. who has to load it ─────────────────────────────────────────────────────

-- These load own_dirs.lua themselves.
local SHARED = { "own_dirs.lua", "fake_tree.lua", "native_drive.lua", "top_level_fixture.lua" }

-- Not started on their own: a config for `nvim -u` sets folders of its own (minimal_neotree.lua) or runs in the
-- sandbox of a sheet, and sparse_repo.lua is handed the fake_tree.lua it works on.
local EXEMPT = {
  ["minimal_init_sheet_files.lua"] = true,
  ["minimal_neotree.lua"] = true,
  ["own_dirs_spec.lua"] = true, -- names the calls it looks for
  ["sparse_repo.lua"] = true,
}

---Does this script load the plugin before its folders are throwaway ones?
---@param text string
---@return boolean
local function forgets(text)
  local code = {}
  for line in vim.gsplit(text, "\n", { plain = true }) do
    if not line:match("^%s*%-%-") then code[#code + 1] = line end
  end
  local src = table.concat(code, "\n")
  local uses
  for _, module in ipairs({ "filetree", "filetree%.features" }) do
    for _, call in ipairs({ "require%(%s*", "require%s*,%s*", "require%s+" }) do
      local at = src:find(call .. "[\"']" .. module .. "[\"']")
      if at and (not uses or at < uses) then uses = at end
    end
  end
  if not uses then return false end
  for _, name in ipairs(SHARED) do
    local at = src:find("/" .. name, 1, true)
    if at and at < uses then return false end
  end
  return true
end

ok("a script without it is seen", forgets('local ft = require("filetree")\nft.setup({})'))
ok(
  "so is one that loads it too late",
  forgets('pcall(require, "filetree")\ndofile(d .. "/own_dirs.lua")')
)
ok(
  "a comment does not count",
  forgets('-- dofile(d .. "/own_dirs.lua")\nrequire("filetree.features")')
)
ok(
  "one that loads it first is fine",
  not forgets('dofile(d .. "/own_dirs.lua")\nrequire("filetree").setup({})')
)

local seen, bad = 0, {}
for name, kind in vim.fs.dir(here) do
  if kind == "file" and name:match("%.lua$") and not EXEMPT[name] then
    seen = seen + 1
    if forgets(table.concat(vim.fn.readfile(here .. "/" .. name), "\n")) then
      bad[#bad + 1] = name
    end
  end
end
table.sort(bad)
ok("the scripts were looked at", seen > 100, tostring(seen))
ok(
  "every script that loads the plugin loads own_dirs.lua first",
  #bad == 0,
  table.concat(bad, ", ")
)

-- ── 3. started directly ───────────────────────────────────────────────────────

local work = vim.fs.normalize(vim.fn.tempname())
vim.fn.mkdir(work, "p")

---Starts a script the way a person does, with a home of its own.
---@param script string  absolute path
---@param tag string
---@return integer code, string[] written, string output
local function start(script, tag)
  local home = work .. "/" .. tag
  -- scripts/test.sh names the libraries in variables these scripts do not all read
  local env = {
    FILETREE_LIB_NVIM = vim.env.FILETREE_LIB_NVIM or vim.env.LIB_NVIM_DIR,
    FILETREE_UI_NVIM = vim.env.FILETREE_UI_NVIM or vim.env.UI_NVIM_DIR,
  }
  for _, name in ipairs({ "data", "state", "cache", "config" }) do
    vim.fn.mkdir(home .. "/" .. name, "p")
    env["XDG_" .. name:upper() .. "_HOME"] = home .. "/" .. name
  end
  local run = vim
    .system(
      { vim.v.progpath, "-n", "--clean", "--headless", "-u", "NONE", "-l", script },
      { cwd = root, env = env, text = true }
    )
    :wait(60000)
  local written = vim.fs.find(function(_, path)
    return path:find("/filetree", #home + 1, true) ~= nil
  end, { path = home, type = "file", limit = math.huge })
  return run.code, written, (run.stdout or "") .. (run.stderr or "")
end

for _, name in ipairs({ "cwd_mode.lua", "feature_setup_fresh_spec.lua" }) do
  local code, written, output = start(here .. "/" .. name, name)
  ok(name .. " passes when started directly", code == 0, output:sub(-400))
  ok(
    name .. " writes nothing into the folders of the person",
    #written == 0,
    table.concat(written, ", ")
  )
end

-- the same start without own_dirs.lua, so that "nothing" above means something
local without = work .. "/without.lua"
local text = table.concat(vim.fn.readfile(here .. "/feature_setup_fresh_spec.lua"), "\n")
text = text
  :gsub("local own_dirs =%s*dofile%b()", function()
    return 'local own_dirs = { data = vim.fn.stdpath("data") }'
  end)
  :gsub('debug%.getinfo%(1, "S"%)%.source:sub%(2%)', function()
    return ("%q"):format(here .. "/feature_setup_fresh_spec.lua")
  end)
vim.fn.writefile(vim.split(text, "\n", { plain = true }), without)
local _, written, output = start(without, "without")
ok("without own_dirs.lua the same script does write there", #written > 0, output:sub(-400))

vim.fn.delete(work, "rf")
print(("own_dirs_spec: %d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
