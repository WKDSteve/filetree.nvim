-- helper/bench/match.lua -- how long an index takes to open, and a key to be answered.
--
--   nvim --clean --headless -u NONE -l helper/bench/match.lua <filetree-helper> <root> [rounds]
--
-- Every query is typed key by key. A key counts from the call until the last answer is on the editor's
-- main loop (200 rows with positions). Median per key, then the slowest key. Only reads.

local exe, root, rounds = arg[1], arg[2], tonumber(arg[3] or "5")
local QUERIES = { "init", "readme md", "native view", "TESTS spec", "engines/snacks", "xqzvk" }
local uv = vim.uv

local answers = {}
package.loaded["ft_bench_sink"] = {
  on = function(kind, gen, payload)
    if kind ~= "rows" then answers[gen] = { kind, payload } end
  end,
}
local chan = vim.fn.jobstart(
  { exe },
  { rpc = true, env = { FILETREE_HELPER_SINK = "ft_bench_sink" } }
)
local generation = 0

---@return number ms
---@return table payload
local function ask(method, ...)
  generation = generation + 1
  local gen, started = generation, uv.hrtime()
  vim.rpcnotify(chan, method, gen, ...)
  vim.wait(60000, function()
    return answers[gen] ~= nil
  end, 1)
  local ms = (uv.hrtime() - started) / 1e6
  local kind, payload = unpack(answers[gen] or { "nothing" })
  assert(kind == "index" or kind == "matched", vim.inspect(payload))
  return ms, payload
end

assert(vim.rpcrequest(chan, "ping").protocol >= 4, "this program has no index")
local ms, state = ask("index_open", root)
local index = generation
print(("index  %8.1f ms  %d files%s"):format(ms, state.files, state.stale and "  stale" or ""))

local slowest = { 0 }
for _, query in ipairs(QUERIES) do
  for len = 1, #query do
    local times, hits = {}, 0
    for _ = 1, rounds do
      -- what was typed before, as in a picker: its hits are what this key narrows
      ask("match", index, query:sub(1, len - 1))
      local took, summary = ask("match", index, query:sub(1, len))
      times[#times + 1], hits = took, summary.hits
    end
    table.sort(times)
    local median = times[math.ceil(#times / 2)]
    if median > slowest[1] then slowest = { median, query:sub(1, len) } end
    print(("key    %8.1f ms  %-16s %d hits"):format(median, query:sub(1, len), hits))
  end
end
print(("slowest key %.1f ms (%s)"):format(slowest[1], slowest[2]))
vim.fn.jobstop(chan)
