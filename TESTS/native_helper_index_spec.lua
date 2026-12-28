-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil
-- TESTS/native_helper_index_spec.lua -- protocol 4 of the helper process (helper/): `ping` says it, an
-- index has what the deep listing has, a match sends its best rows first with the bytes that matched,
-- the next match takes the place of the one before, the index follows a change, and a wrong request
-- is answered with an error instead of silence. Straight over msgpack-RPC, without a client: the
-- client of the index comes with lib.nvim.
--
--   nvim --clean --headless -u NONE -l TESTS/native_helper_index_spec.lua
--
-- The program: $FILETREE_HELPER_TEST, else helper/target/release/ of this repository. Without one, on
-- the workstation (NVIM_MACHINE_ROLE), or with a program of an older protocol the cases say n/a.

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
  say(("\nfiletree.nvim native_helper_index_spec: %d passed, %d failed"):format(passed, failed))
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
local dir = uv.fs_realpath(vim.fn.tempname():match("^(.*)[/\\]")):gsub("\\", "/")
  .. ("/ft_helper_index_%d"):format(uv.hrtime() % 1e9)
local function mkfile(rel)
  local path = dir .. "/" .. rel
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  vim.fn.writefile({ "x" }, path)
end
vim.fn.mkdir(dir .. "/.git", "p")
mkfile("lua/filetree/init.lua")
mkfile("lua/filetree/view/render.lua")
mkfile("docs/über uns.md")
mkfile("build/init.lua")
vim.fn.writefile({ "build/" }, dir .. "/.gitignore")
for i = 1, 250 do
  mkfile(("many/f%03d.txt"):format(i))
end

-- ── the process ──────────────────────────────────────────────────────────────
local answers = {} ---@type table<integer, { [1]: string, [2]: any }[]>
package.loaded["ft_index_spec_sink"] = {
  on = function(kind, gen, payload)
    answers[gen] = answers[gen] or {}
    table.insert(answers[gen], { kind, payload })
  end,
}
local chan = vim.fn.jobstart({ exe }, {
  rpc = true,
  env = { FILETREE_HELPER_SINK = "ft_index_spec_sink" },
})

local generation = 0
local function tell(method, ...)
  generation = generation + 1
  vim.rpcnotify(chan, method, generation, ...)
  return generation
end

---The first answer of `kind` (or an error) to `gen`, waiting for it.
local function answer(gen, kind)
  local function seen()
    for _, one in ipairs(answers[gen] or {}) do
      if one[1] == kind or one[1] == "error" then return one end
    end
  end
  vim.wait(15000, function()
    return seen() ~= nil
  end, 5)
  local one = seen() or { "nothing" }
  return one[1], one[2]
end

---@return table[] rows
---@return table summary
---@return integer batches
local function match(index, query, opts)
  local gen = tell("match", index, query, opts)
  local _, summary = answer(gen, "matched")
  local rows, batches = {}, 0
  for _, one in ipairs(answers[gen]) do
    if one[1] == "rows" then
      batches = batches + 1
      vim.list_extend(rows, one[2])
    end
  end
  return rows, summary, batches
end

local function paths(rows)
  return vim.tbl_map(function(row)
    return row[1]
  end, rows)
end

-- ── what it answers ──────────────────────────────────────────────────────────
eq("ping names the protocol", vim.rpcrequest(chan, "ping").protocol, protocol)

local index = tell("index_open", dir)
-- asked before the index is read: answered when it is
local early = tell("match", index, "render")
local kind, state = answer(index, "index")
eq("the index is read", { kind, state.files, state.stale }, { "index", 254, nil })
eq("a match asked for before that is answered", (answer(early, "matched")), "matched")

local rows, summary = match(index, "init")
eq("an ignored folder is not in it", paths(rows), { "lua/filetree/init.lua" })
eq("the summary counts", { summary.hits, summary.files }, { 1, 254 })
eq("the bytes that matched, from 0", rows[1][3], { 13, 14, 15, 16 })
eq("words in any order", paths((match(index, "render lua"))), { "lua/filetree/view/render.lua" })
eq("smart case", paths((match(index, "INIT"))), {})

rows = match(index, "über")
eq("a path that is not ASCII comes back as it was", paths(rows), { "docs/über uns.md" })
eq("... and its positions are bytes", rows[1][3], { 5, 7, 8, 9 })

local batches
rows, summary, batches = match(index, "txt", { limit = 210, positions = false })
eq("as many rows as asked for, all hits counted", { #rows, summary.hits }, { 210, 250 })
eq("... in batches", batches, 3)
eq("... without positions", #rows[1], 2)
eq("... the same score by name", { rows[1][1], rows[210][1] }, {
  "many/f001.txt",
  "many/f210.txt",
})
eq("without a query all of them by name", paths((match(index, "", { limit = 2 }))), {
  ".gitignore",
  "docs/über uns.md",
})

-- Two at once: the second takes the place of the first. The first may have been answered before the
-- second was read; what it must not do is answer after it.
local first = tell("match", index, "f")
local second = tell("match", index, "f0")
answer(second, "matched")
local order = {}
for gen, list in pairs({ [first] = answers[first] or {}, [second] = answers[second] }) do
  for _, one in ipairs(list) do
    if one[1] == "matched" then order[#order + 1] = gen end
  end
end
eq("the newer match is answered", vim.tbl_contains(order, second), true)

-- ── it follows the folder ────────────────────────────────────────────────────
mkfile("lua/filetree/new/later.lua")
vim.fn.delete(dir .. "/lua/filetree/init.lua")
local found
vim.wait(15000, function()
  found = paths((match(index, "lua")))
  return #found == 2 and vim.tbl_contains(found, "lua/filetree/new/later.lua")
end, 50)
table.sort(found)
eq("a new folder is in it, a deleted file is not", found, {
  "lua/filetree/new/later.lua",
  "lua/filetree/view/render.lua",
})
local last = answers[index][#answers[index]]
eq("... and it said so", { last[1], last[2].files, last[2].stale }, { "index", 254, nil })

-- ── wrong requests ───────────────────────────────────────────────────────────
eq("an unknown index is an error", (answer(tell("match", 4711, "x"), "matched")), "error")
eq("a wrong option too", (answer(tell("match", index, "x", { limit = "all" }), "matched")), "error")
eq("a root that is no text", (answer(tell("index_open"), "index")), "error")
eq("a root that is not there", (answer(tell("index_open", dir .. "/none"), "index")), "error")
eq(
  "links are not followed by an index",
  (answer(tell("index_open", dir, { follow = true }), "index")),
  "error"
)
vim.rpcnotify(chan, "index_close", index)
eq("a closed index is gone", (answer(tell("match", index, "x"), "matched")), "error")
eq("the process is still there", vim.rpcrequest(chan, "ping").protocol, protocol)

vim.fn.jobstop(chan)
vim.fn.jobwait({ chan }, 5000)
vim.fn.delete(dir, "rf")
finish()
