-- scripts/consumer_drives.lua -- run the drives of the consumer plugins through the real own tree of this
-- filetree.nvim and say which failed.
--
-- A consumer (tasks.nvim, images.nvim, sessions.nvim, replacer.nvim, ...) keeps its run through the own tree
-- in its own repository, on this plugin's bench `TESTS/native_drive.lua`, and leaves it out of its suite:
-- filetree.nvim is no dependency of it. This script is the place where those runs meet a change of
-- filetree.nvim. A drive is found by a convention, so a new consumer joins without a list to edit:
--
--   <repos>/<name>/TESTS/<anything>tree_drive<anything>.lua   that names `native_drive.lua` in its text
--
-- Each runs in its own Neovim (`nvim --clean --headless -u NONE -l <file>`) from the consumer's root, with
-- `$FILETREE_NVIM_DIR` set to the checkout under test. A drive passes when it exits 0 and its last line
-- counts at least one passed case; one that ran nothing ("0 passed") counts as failed: with the tree named,
-- an "n/a" means the drive no longer reaches it.
--
-- Usage:
--   nvim --clean --headless -u NONE -l scripts/consumer_drives.lua [--filetree=<dir>] [--repos=<dir>]
--        [--only=<name>,...] [--timeout=<s>] [--list]
--
--   --filetree  the filetree.nvim to run against (default: the checkout this script lies in)
--   --repos     the folder that holds the consumer checkouts (default: $REPOS_DIR, else the parent of
--               --filetree)
--   --only      run the drives of these repositories only
--   --timeout   seconds per drive (default 300)
--   --list      name the drives found and run nothing
--
-- Exit 0: every drive passed (or none was found with --list); 1: a drive failed or none was found; 2: usage.

local function out(text)
  io.stdout:write(text, "\n")
end

local function norm(path)
  return (vim.fs.normalize(path):gsub("\\", "/"))
end

local here = norm(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h"))

local opts = { timeout = 300 }
for _, a in ipairs(_G.arg or {}) do
  local key, value = a:match("^%-%-([%w_]+)=(.*)$")
  if a == "--list" then
    opts.list = true
  elseif a == "--help" or a == "-h" then
    opts.help = true
  elseif key == "filetree" or key == "repos" or key == "only" or key == "timeout" then
    opts[key] = value
  else
    out("consumer_drives: unknown argument " .. a)
    os.exit(2)
  end
end
if opts.help then
  out(
    "usage: nvim --clean --headless -u NONE -l scripts/consumer_drives.lua [--filetree=<dir>]"
      .. " [--repos=<dir>] [--only=<name>,...] [--timeout=<s>] [--list]"
  )
  os.exit(0)
end

local filetree = norm(opts.filetree or vim.fs.dirname(here))
if not vim.uv.fs_stat(filetree .. "/TESTS/native_drive.lua") then
  out("consumer_drives: no filetree.nvim bench at " .. filetree .. "/TESTS/native_drive.lua")
  os.exit(2)
end
local repos = norm(opts.repos or vim.env.REPOS_DIR or vim.fs.dirname(filetree))
if not vim.uv.fs_stat(repos) then
  out("consumer_drives: no folder " .. repos)
  os.exit(2)
end
local timeout_s = tonumber(opts.timeout)
if not timeout_s or timeout_s <= 0 then
  out("consumer_drives: --timeout takes a positive number of seconds")
  os.exit(2)
end
local only = nil
if opts.only and opts.only ~= "" then
  only = {}
  for name in opts.only:gmatch("[^,]+") do
    only[vim.trim(name)] = true
  end
end

---Whether the file names the bench (a file that only shares the name is no drive).
local function names_bench(path)
  local fd = io.open(path, "rb")
  if not fd then return false end
  local text = fd:read("*a") or ""
  fd:close()
  return text:find("native_drive.lua", 1, true) ~= nil
end

---Whether `root` is a linked Git worktree (`.git` is a file): a second copy of a checkout beside it, often
---somebody's work in progress, and its drive would run twice.
local function linked_worktree(root)
  local stat = vim.uv.fs_stat(root .. "/.git")
  return stat ~= nil and stat.type == "file"
end

---The drives under `repos`, sorted: `{ repo, rel, path, root }`.
local function find_drives()
  local found = {}
  for name, kind in vim.fs.dir(repos) do
    local root = repos .. "/" .. name
    if
      (kind == "directory" or kind == "link")
      and (not only or only[name])
      and norm(root) ~= filetree
      and name ~= "filetree.nvim"
      and not linked_worktree(root)
    then
      local tests = root .. "/TESTS"
      if vim.uv.fs_stat(tests) then
        for file, fkind in vim.fs.dir(tests) do
          if
            fkind == "file"
            and file:match("tree_drive[%w_]*%.lua$")
            and names_bench(tests .. "/" .. file)
          then
            found[#found + 1] =
              { repo = name, rel = "TESTS/" .. file, path = tests .. "/" .. file, root = root }
          end
        end
      end
    end
  end
  table.sort(found, function(a, b)
    return a.repo == b.repo and a.rel < b.rel or a.repo < b.repo
  end)
  return found
end

local drives = find_drives()
if #drives == 0 then
  out("consumer_drives: no drive found under " .. repos)
  os.exit(1)
end
if opts.list then
  for _, d in ipairs(drives) do
    out(("%s  %s"):format(d.repo, d.rel))
  end
  os.exit(0)
end

-- The child gets the environment of this run, with the tree under test named and nothing of a person's
-- vault or editor state: each drive clears those and sends XDG_* to a temp folder itself.
local env = { FILETREE_NVIM_DIR = filetree }
for _, dep in ipairs({ "lib.nvim", "ui.nvim" }) do
  local var = dep:upper():gsub("%.", "_") .. "_DIR"
  if (vim.env[var] or "") == "" and vim.uv.fs_stat(repos .. "/" .. dep .. "/lua") then
    env[var] = repos .. "/" .. dep
  end
end

local nvim = vim.v.progpath
local failed = {}
out(("consumer drives against %s (%d found under %s)"):format(filetree, #drives, repos))
for _, d in ipairs(drives) do
  local started = vim.uv.hrtime()
  local res = vim
    .system({ nvim, "--clean", "--headless", "-u", "NONE", "-l", d.path }, {
      cwd = d.root,
      env = env,
      text = true,
      timeout = timeout_s * 1000,
    })
    :wait()
  local ms = math.floor((vim.uv.hrtime() - started) / 1e6)
  local text = (res.stdout or "") .. (res.stderr or "")
  local passed, nfailed = nil, nil
  for p, f in text:gmatch("(%d+) passed, (%d+) failed") do
    passed, nfailed = tonumber(p), tonumber(f)
  end
  local why
  if res.signal and res.signal ~= 0 or res.code == 124 then
    why = ("timed out after %d s"):format(timeout_s)
  elseif res.code ~= 0 then
    why = ("exit %d"):format(res.code)
  elseif not passed then
    why = "no result line"
  elseif passed == 0 then
    why = "ran nothing"
  elseif nfailed > 0 then
    why = nfailed .. " failed"
  end
  if why then
    failed[#failed + 1] = d
    out(("FAIL  %s  %s  (%s, %d ms)"):format(d.repo, d.rel, why, ms))
    for line in text:gmatch("[^\n]+") do
      if
        line:find("FAIL", 1, true)
        or line:find("Error", 1, true)
        or line:find("error", 1, true)
      then
        out("      " .. line)
      end
    end
  else
    out(("ok    %s  %s  (%d passed, %d ms)"):format(d.repo, d.rel, passed, ms))
  end
end
out(("\n%d drives, %d failed"):format(#drives, #failed))
os.exit(#failed == 0 and 0 or 1)
