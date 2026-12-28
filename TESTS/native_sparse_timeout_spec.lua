-- TESTS/native_sparse_timeout_spec.lua -- a git that does not answer is stopped: nothing it said is shown, it is
-- said once, and it is not asked again. A real, throwaway repository; the git that hangs is a stand-in.
--
--   nvim --clean --headless -u NONE -l TESTS/native_sparse_timeout_spec.lua

-- argv as the plugin names it, not the full path it starts: that is planted_program_spec.lua's business
package.loaded["filetree.util.start_argv"] = nil
package.preload["filetree.util.start_argv"] = function()
  return function(argv)
    return argv
  end
end

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local t = dofile(here .. "/fake_tree.lua")
local r = dofile(here .. "/sparse_repo.lua")(t)
local native = require("filetree.native")
local git = require("filetree.native.sparse.git")
local checkout = require("filetree.native.sparse.checkout")

-- ── the stand-in ──────────────────────────────────────────────────────────────

---Which git does not answer; nil: all of them do.
local match = nil
local hung, killed = {}, 0
local real_system = vim.system
vim.system = function(argv, opts, on_exit)
  local stands_in = match ~= nil and table.concat(argv, " "):find(match, 1, true) ~= nil
  -- The limit is read once git runs. The real git gets time: on a busy machine it takes longer than the stand-in may.
  git.TIMEOUT_MS = stands_in and 200 or 60000
  if stands_in then
    hung[#hung + 1] = on_exit
    -- it had said a part before it hung
    if opts.stdout then opts.stdout(nil, "S 100644 " .. ("a"):rep(40) .. " 0\tghost\0") end
    return {
      kill = function()
        killed = killed + 1
      end,
    }
  end
  return real_system(argv, opts, on_exit)
end

local function heard(text)
  local n = 0
  for _, line in ipairs(t.said) do
    if tostring(line):find(text, 1, true) then n = n + 1 end
  end
  return n
end
local LATE = "git did not answer within 0.2 s"

r.repo("a", { ["keep/x"] = "X", ["off/one"] = "1", ["top"] = "T" })
r.git("a", "sparse-checkout", "set", "--cone", "keep")
r.setup()

-- ── the first reading ─────────────────────────────────────────────────────────

match, t.said = "ls-files", {}
local view = r.tree("a")
r.wait(function()
  return heard(LATE) > 0
end)
t.eq("a git that hangs is stopped and named", { heard(LATE), killed }, { 1, 1 })
t.eq("... nothing of what it had said is shown", r.rows(view), { "keep/", "top" })
hung[1]({ code = 0, signal = 0, stdout = "", stderr = "" })
view:refresh()
vim.wait(400)
t.eq(
  "... its late end changes nothing, and it is not asked again",
  { r.rows(view), #hung, heard(LATE) },
  { { "keep/", "top" }, 1, 1 }
)

-- ── after a reading that worked ───────────────────────────────────────────────

match = nil
r.git("a", "sparse-checkout", "set", "--cone", "off")
view:refresh()
r.wait(function()
  return r.line(view, "~keep/") ~= nil
end)
t.eq("the next one that answers is shown", r.rows(view), { "~keep/", "off/", "top" })

match, t.said = "ls-files", {}
r.git("a", "sparse-checkout", "set", "--cone", "keep")
view:refresh()
r.wait(function()
  return heard(LATE) > 0
end)
r.wait(function()
  return r.line(view, "~keep/") == nil
end)
t.eq(
  "what was hidden before is not shown beside new rules",
  { r.rows(view), heard(LATE) },
  { { "keep/", "top" }, 1 }
)

-- ── looking at a file, and checking one out ───────────────────────────────────

match = nil
require("filetree.native.sparse").reset()
view:refresh()
r.wait(function()
  return r.line(view, "~off/") ~= nil
end)
r.at(view, "~off/")
r.press("l")

match, t.said = "ls-tree", {}
r.at(view, "~one")
r.press("<CR>")
r.wait(function()
  return #t.said > 0
end)
t.eq("<CR> says it", heard(LATE), 1)

vim.api.nvim_list_uis = function()
  return { {} }
end
local asked = 0
require("lib.nvim.ui.dialog").ask = function()
  asked = asked + 1
end
match, t.said = "core.sparseCheckoutCone", {}
checkout.ask({ top = t.path("a"), rel = "off" }, true)
r.wait(function()
  return #t.said > 0
end)
t.eq("the mode unknown: nothing is asked or added", { asked, heard(LATE) }, { 0, 1 })

vim.system = real_system
native.reset()
vim.cmd.cd("/")
t.finish("native_sparse_timeout_spec")
