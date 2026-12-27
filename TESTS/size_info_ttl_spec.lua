-- TESTS/size_info_ttl_spec.lua -- how long size_info serves a measured size from its cache:
-- `file_ttl_ms` and `dir_ttl_ms`. The clock and the process start are stubbed: nothing is spawned.
--
--   nvim --clean --headless -u NONE -l TESTS/size_info_ttl_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
require("filetree.native.fs.helper").configure(false)
local schema = require("filetree.config.schema")
local size_info = require("filetree.features.ui.size_info")
size_info._queue_opts = { max_running = 2, quiet_ms = 0, render_ms = 1 }

local clock = 1000000
vim.uv.now = function()
  return clock
end
local walks = 0
require("filetree.util.live_procs").spawn = function(_, _, on_exit)
  walks = walks + 1
  on_exit({ code = 0, signal = 0, stdout = vim.fn.has("win32") == 1 and "4096" or "4\tsub" })
  return {}
end

local function settle()
  vim.wait(30, function()
    return false
  end)
end

-- ── the values the schema lets through ────────────────────────────────────────
for _, key in ipairs({ "file_ttl_ms", "dir_ttl_ms" }) do
  for _, bad in ipairs({ 0, -1, 999, 0 / 0, math.huge, "5000" }) do
    local issues = {}
    local clean = schema.check_feature("size_info", { [key] = bad }, issues)
    t.eq(("%s = %s is dropped"):format(key, tostring(bad)), clean[key], nil)
    t.eq(("%s = %s is reported"):format(key, tostring(bad)), #issues, 1)
  end
  local issues = {}
  local clean = schema.check_feature("size_info", { [key] = 1000 }, issues)
  t.eq(key .. " = 1000 passes", { clean[key], #issues }, { 1000, 0 })
end

-- ── the cache follows them ────────────────────────────────────────────────────
vim.fn.mkdir(t.path("sub"), "p")
local buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "a.txt", "sub" })
local adapter = vim.tbl_extend("force", t.adapter, {
  get_bufnr = function()
    return buf
  end,
  get_node_at_line = function(_, line)
    if line == 0 then return { path = t.path("a.txt"), type = "file" } end
    return { path = t.path("sub"), type = "directory" }
  end,
})

local function file_size()
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
    if mark[2] == 0 then return mark[4].virt_text[1][1] end
  end
end

---The walks and the file's text after each step past a first measurement.
local function run(config, steps)
  size_info.teardown()
  t.put("a.txt", { "A" })
  walks = 0
  size_info.setup(
    vim.tbl_extend("force", { enabled = true, autocmds_enabled = false }, config),
    adapter
  )
  settle()
  local first = file_size()
  t.put("a.txt", { string.rep("x", 500) })
  local start, out = clock, {}
  for i, after in ipairs(steps) do
    clock = start + after
    size_info._render()
    settle()
    out[i] = { walks, file_size() ~= first }
  end
  return out
end

t.eq(
  "default: a file is kept 5 s, a folder 60 s",
  run({}, { 4999, 5000, 59999, 60000 }),
  { { 1, false }, { 1, true }, { 1, true }, { 2, true } }
)
t.eq(
  "file_ttl_ms and dir_ttl_ms set both times",
  run({ file_ttl_ms = 2000, dir_ttl_ms = 3000 }, { 1999, 2000, 2999, 3000 }),
  { { 1, false }, { 1, true }, { 1, true }, { 2, true } }
)
size_info.teardown()

t.finish("size_info_ttl_spec")
