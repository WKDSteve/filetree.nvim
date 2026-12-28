-- TESTS/native_helper_index_budget_spec.lua -- what the index of the helper process (helper/) is for: a key typed
-- into a picker is answered at least twice as fast as a matcher in Lua answers it over the same paths. If
-- it is not, the picker is better off without the program, and this file is red.
--
--   nvim --clean --headless -u NONE -l TESTS/native_helper_index_budget_spec.lua
--
-- Both are timed in the same run, so a slow machine slows both. A key counts from
-- the call until the last answer is on the editor's main loop: 200 rows with positions, as a picker asks.
--
-- The program: as in native_helper_index_spec.lua; without one the cases say n/a.

local this = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(this, ":p:h:h")
local uv = vim.uv

local function say(text)
  io.stdout:write(text, "\n")
end

local passed, failed = 0, 0
local function eq(name, got, want)
  if vim.deep_equal(got, want) then
    passed = passed + 1
    say("  ok   " .. name)
  else
    failed = failed + 1
    say(("  FAIL %s  -- got %s want %s"):format(name, vim.inspect(got), vim.inspect(want)))
  end
end

local function finish()
  say(
    ("\nfiletree.nvim native_helper_index_budget_spec: %d passed, %d failed"):format(passed, failed)
  )
  vim.cmd(failed > 0 and "cq" or "qa!")
end

local function na(why)
  say("  n/a  the index of the helper process (" .. why .. ")")
  finish()
end

if vim.trim(vim.env.NVIM_MACHINE_ROLE or ""):lower() == "workstation" then
  return na("workstation: nothing native is started here")
end
local exe = vim.env.FILETREE_HELPER_TEST
if not exe or exe == "" then
  local windows = vim.fn.has("win32") == 1
  exe = root .. "/helper/target/release/filetree-helper" .. (windows and ".exe" or "")
end
if not uv.fs_stat(exe) then
  return na("no program built (cargo build --release --manifest-path helper/Cargo.toml)")
end
local version = vim.system({ exe, "--version" }, { text = true }):wait(30000)
local protocol = tonumber(tostring(version.stdout):match("%(protocol (%d+)%)"))
if not protocol or protocol < 4 then
  return na("this program speaks protocol " .. tostring(protocol))
end

-- ── the fixture ──────────────────────────────────────────────────────────────
local FACTOR = 2
local FOLDERS, FILES = 200, 100
local QUERIES = { "init", "view render", "xqzvk" }

local dir = uv.fs_realpath(vim.fn.tempname():match("^(.*)[/\\]")):gsub("\\", "/")
  .. ("/ft_helper_budget_%d"):format(uv.hrtime() % 1e9)
local WORDS = { "view", "render", "init", "config", "source", "native", "window", "status" }
local files = {} ---@type string[]
for i = 1, FOLDERS do
  local folder = ("lua/%s/%s_%03d"):format(WORDS[i % 8 + 1], WORDS[math.floor(i / 8) % 8 + 1], i)
  vim.fn.mkdir(dir .. "/" .. folder, "p")
  for j = 1, FILES do
    local rel = ("%s/%s_%s_%02d.lua"):format(
      folder,
      WORDS[j % 8 + 1],
      WORDS[math.floor(j / 8) % 8 + 1],
      j
    )
    local fd = assert(uv.fs_open(dir .. "/" .. rel, "w", 420))
    uv.fs_close(fd)
    files[#files + 1] = rel
  end
end

-- ── the matcher in Lua ───────────────────────────────────────────────────────
---Positions of `word` in `path` as a subsequence, with a score for runs and word starts.
local function match_word(path, word, positions)
  local at, score, last = 0, 0, -1
  for k = 1, #word do
    at = path:find(word:sub(k, k), at + 1, true)
    if not at then return nil end
    if at == last + 1 then
      score = score + 8
    elseif at == 1 or path:find("^[/_.]", at - 1) then
      score = score + 6
    end
    last = at
    positions[#positions + 1] = at - 1
  end
  return score
end

---@return table[] rows  The best 200: path, score, positions.
---@return integer hits
local function in_lua(query)
  local words, hits = vim.split(query, " ", { plain = true, trimempty = true }), {}
  for _, path in ipairs(files) do
    local score, positions = 0, {}
    for _, word in ipairs(words) do
      local one = match_word(path, word, positions)
      if not one then
        score = nil
        break
      end
      score = score + one
    end
    if score then hits[#hits + 1] = { path, score, positions } end
  end
  table.sort(hits, function(a, b)
    if a[2] ~= b[2] then return a[2] > b[2] end
    return a[1] < b[1]
  end)
  return vim.list_slice(hits, 1, 200), #hits
end

-- ── the process ──────────────────────────────────────────────────────────────
local answers = {} ---@type table<integer, { [1]: string, [2]: any }>
local rows = 0
package.loaded["ft_index_budget_sink"] = {
  on = function(kind, gen, payload)
    if kind == "rows" then
      rows = rows + #payload
    else
      answers[gen] = { kind, payload }
    end
  end,
}
local chan = vim.fn.jobstart({ exe }, {
  rpc = true,
  env = { FILETREE_HELPER_SINK = "ft_index_budget_sink" },
})
-- Both sides above what else runs here, where that is allowed (not on Linux without rights): the program waits
-- for the last of its threads, so on a machine without a free core it is the other work that is timed.
pcall(uv.os_setpriority, 0, -7)
pcall(uv.os_setpriority, vim.fn.jobpid(chan), -7)

local generation = 0
local function ask(method, ...)
  generation = generation + 1
  local gen = generation
  vim.rpcnotify(chan, method, gen, ...)
  vim.wait(60000, function()
    return answers[gen] ~= nil
  end, 1)
  return unpack(answers[gen] or { "nothing", {} })
end

---@return number ms
local function timed(fn, ...)
  local started = uv.hrtime()
  fn(...)
  return (uv.hrtime() - started) / 1e6
end

local kind, state = ask("index_open", dir)
local index = generation
eq("the index has all files", { kind, state.files }, { "index", #files })

-- ── key by key ───────────────────────────────────────────────────────────────
local keys = {} ---@type { typed: string, before: string }[]
for _, query in ipairs(QUERIES) do
  for len = 1, #query do
    keys[#keys + 1] = { typed = query:sub(1, len), before = query:sub(1, len - 1) }
  end
end

-- The fastest of five each: what the work costs, without what else ran at that moment.
local slowest = { helper = 0, plain = 0 }
for _, key in ipairs(keys) do
  local plain = math.huge
  for _ = 1, 5 do
    plain = math.min(plain, timed(in_lua, key.typed))
  end
  slowest.plain = math.max(slowest.plain, plain)
end
local budget = slowest.plain / FACTOR
for _, key in ipairs(keys) do
  local helper, tries = math.huge, 0
  -- not one inside the budget: more of them, a program that is too slow stays too slow
  while tries < 5 or (helper > budget and tries < 30) do
    ask("match", index, key.before)
    helper = math.min(helper, timed(ask, "match", index, key.typed))
    tries = tries + 1
  end
  if helper > slowest.helper then
    slowest.helper, slowest.key = helper, key.typed
  end
  if helper > budget then break end -- red already, the other keys would only take time
end

rows = 0
local _, summary = ask("match", index, "init")
local best, hits = in_lua("init")
eq("both find the same number", summary.hits, hits)
eq("... and send as many rows", rows, #best)

say(
  ("  info slowest key %q: helper %.1f ms, Lua %.1f ms, %d files"):format(
    slowest.key,
    slowest.helper,
    slowest.plain,
    #files
  )
)
eq(
  ("the slowest key is answered at least %d times as fast as in Lua"):format(FACTOR),
  slowest.helper <= budget,
  true
)

vim.fn.jobstop(chan)
vim.fn.jobwait({ chan }, 5000)
vim.fn.delete(dir, "rf")
finish()
