-- TESTS/compress_taken_name_spec.lua -- a zip never takes the place of one that is being written or
-- appeared meanwhile. No archiver is started: the tool and the spawn are stand-ins.
--
--   nvim --clean --headless -u NONE -l TESTS/compress_taken_name_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
dofile(here .. "/fake_clipboard.lua")
local t = dofile(here .. "/fake_tree.lua")

local archiver = require("filetree.features.system.compress.archiver")
archiver.detect = function()
  return { kind = "zip", exe = "zip" }
end

-- like `zip`: the file appears only when the run is over
local running = {}
require("filetree.util.live_procs").spawn = function(cmd, _, done)
  running[#running + 1] = { out = cmd[5], done = done }
end
local function finish(job, code)
  if code == 0 then vim.fn.writefile({ "zip of run " .. job.out }, job.out) end
  local n = #t.said
  job.done({ code = code, signal = 0, stderr = code == 0 and "" or "broken" })
  vim.wait(1000, function()
    return #t.said > n or #running > 2
  end, 5)
end

local compress = require("filetree.features.system.compress")
compress.setup({ enabled = true, keymap = false }, t.adapter)

t.put("same/a.txt", { "A" })
t.at("same/a.txt")
compress.compress()
compress.compress()
t.eq("two runs are started", #running, 2)
t.eq("... and write different files", running[1].out ~= running[2].out, true)
finish(running[1], 0)
finish(running[2], 1)
t.eq(
  "the second one failing leaves the zip of the first",
  vim.fn.filereadable(t.path("same/a.txt.zip")),
  1
)

-- a name that is taken between the list of jobs and the job
running = {}
t.put("late/a.txt", { "A" })
t.put("late/b.txt", { "B" })
local marks = { t.path("late/a.txt"), t.path("late/b.txt") }
package.loaded["filetree.features"] = {
  load = function()
    return true,
      {
        count = function()
          return #marks
        end,
        get_marked = function()
          return marks
        end,
      }
  end,
}
compress.compress("each")
t.put("late/b.txt.zip", { "somebody else's" })
finish(running[1], 0)
vim.wait(1000, function()
  return #running == 2
end, 5)
t.eq("the second job starts", #running, 2)
t.eq(
  "... and not onto the file that appeared",
  vim.fs.basename(running[2] and running[2].out or "b.txt.zip"),
  "b.txt_2.zip"
)
if running[2] then finish(running[2], 0) end
t.eq("that file is as it was", t.cat("late/b.txt.zip"), "somebody else's")

t.finish("compress_taken_name_spec")
