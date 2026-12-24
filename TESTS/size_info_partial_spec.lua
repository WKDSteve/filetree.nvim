-- TESTS/size_info_partial_spec.lua -- the size of a folder `du` could not read in full, or not at all.
-- The process start is stubbed: nothing is spawned.
--
--   nvim --clean --headless -u NONE -l TESTS/size_info_partial_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
require("filetree.native.fs.helper").configure(false)
local size_info = require("filetree.features.ui.size_info")
size_info._queue_opts = { max_running = 2, quiet_ms = 0, render_ms = 1 }

local answers = {
  part = { code = 1, signal = 0, stdout = vim.fn.has("win32") == 1 and "8192" or "8\tpart" },
  none = { code = 1, signal = 0, stdout = "" },
}
local starts = { part = 0, none = 0 }
require("filetree.util.live_procs").spawn = function(cmd, _, on_exit)
  local name = table.concat(cmd, " "):find("none", 1, true) and "none" or "part"
  starts[name] = starts[name] + 1
  on_exit(answers[name])
  return {}
end

local names = { "part", "none" }
local buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(buf, 0, -1, false, names)
size_info.setup(
  { enabled = true },
  vim.tbl_extend("force", t.adapter, {
    get_bufnr = function()
      return buf
    end,
    get_node_at_line = function(_, line)
      return { path = t.path(names[line + 1]), type = "directory" }
    end,
  })
)
for _ = 1, 20 do
  vim.wait(10, function() end)
  size_info._render()
end
local shown = vim.tbl_map(function(mark)
  return names[mark[2] + 1] .. mark[4].virt_text[1][1]
end, vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true }))
t.eq("the sum of what could be read is shown", (shown[1] or ""):match("^part 8"), "part 8")
t.eq("no size: nothing stands there", #shown, 1)
t.eq("each folder was measured once", starts, { part = 1, none = 1 })
size_info.teardown()

t.finish("size_info_partial_spec")
