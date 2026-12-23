-- lock_hint_spec.lua -- `filetree.util.lock_hint`: the message of a move that failed with EBUSY
-- names the own cwd and the holding processes, and stays unchanged where nothing is known.
--
-- Usage (from the repo root): nvim --clean --headless -u NONE -l TESTS/lock_hint_spec.lua

local this = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(this, ":p:h:h")
vim.opt.rtp:prepend(root)
for _, env in ipairs({ "FILETREE_LIB_NVIM", "LIB_NVIM_PATH", "LIB_NVIM_DIR" }) do
  local v = vim.env[env]
  if v and v ~= "" then vim.opt.rtp:prepend(v) end
end
vim.opt.rtp:prepend(vim.fn.fnamemodify(root, ":h") .. "/lib.nvim")

local passed, failed = 0, 0
local function eq(name, got, want)
  if got == want then
    passed = passed + 1
    print("  ok   " .. name)
  else
    failed = failed + 1
    print(("  FAIL %s  — got %s want %s"):format(name, vim.inspect(got), vim.inspect(want)))
  end
end

local hint = require("filetree.util.lock_hint")
local BUSY = "EBUSY: resource busy or locked"

eq("EBUSY is recognised", hint.is_busy(BUSY), true)
eq("ENOENT is not", hint.is_busy("ENOENT: no such file"), false)
eq("nil is not", hint.is_busy(nil), false)

eq("cwd equal to the folder", hint.cwd_inside("C:\\a\\Case", "c:/a/case/"), true)
eq("cwd below the folder", hint.cwd_inside("C:/a/case", "C:/a/case/sub"), true)
eq(
  "a sibling with the same prefix is not inside",
  hint.cwd_inside("C:/a/case", "C:/a/case2"),
  false
)

eq("no information: message unchanged", hint.format(BUSY, "C:/a", { cwd = "C:/x" }), BUSY)
eq("no opts: message unchanged", hint.format(BUSY, "C:/a"), BUSY)
eq(
  "other errors are never decorated",
  hint.format("EPERM: x", "C:/a", { cwd = "C:/a" }),
  "EPERM: x"
)
eq(
  "own cwd is named",
  hint.format(BUSY, "C:/a", { cwd = "C:/a/b" }),
  BUSY .. " — it is the working directory of this Neovim (:cd elsewhere first)"
)
eq(
  "holders are named with PID",
  hint.format(
    BUSY,
    "C:/a",
    { cwd = "C:/x", holders = { { pid = 12, name = "wezterm" }, { pid = 7, name = "nvim" } } }
  ),
  BUSY .. " — held by wezterm (PID 12), nvim (PID 7)"
)
eq(
  "cwd and holders together",
  hint.format(BUSY, "C:/a", { cwd = "C:/a", holders = { { pid = 1, name = "x" } } }),
  BUSY .. " — it is the working directory of this Neovim (:cd elsewhere first); held by x (PID 1)"
)

-- explain(): fake lib lock module
local function fake(lock)
  package.loaded["lib.nvim.cross.fs.lock"] = lock
end
local got
fake({
  supported = function()
    return true
  end,
  who = function(_, cb)
    cb({ { pid = 5, name = "AV" } })
  end,
})
hint.explain(BUSY, "C:/zzz", function(m)
  got = m
end)
eq("explain adds the looked-up holder", got, BUSY .. " — held by AV (PID 5)")

fake({
  supported = function()
    return true
  end,
  who = function(_, cb)
    cb(nil, "boom")
  end,
})
got = nil
hint.explain(BUSY, "C:/zzz", function(m)
  got = m
end)
eq("lookup error: old message", got, BUSY)

-- the Restart Manager knows files only: for a folder the lookup never names anyone
local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
got = nil
hint.explain(BUSY, dir, function(m)
  got = m
end)
eq(
  "a folder nobody is named for: what to look for",
  got,
  BUSY
    .. " — another program works in this folder or has a file in it open"
    .. " (a terminal that did cd into it? Windows does not say which)"
)
eq(
  "a named holder needs no guess",
  hint.format(BUSY, dir, { holders = { { pid = 1, name = "x" } }, folder = true }),
  BUSY .. " — held by x (PID 1)"
)

fake({
  supported = function()
    return true
  end,
  who = function()
    error("spawn failed")
  end,
})
got = nil
hint.explain(BUSY, "C:/zzz", function(m)
  got = m
end)
eq("a throwing lookup: old message, no error", got, BUSY)

fake({
  supported = function()
    return false
  end,
})
got = nil
hint.explain(BUSY, vim.fn.getcwd(), function(m)
  got = m
end)
eq(
  "unsupported platform still names the own cwd",
  got,
  BUSY .. " — it is the working directory of this Neovim (:cd elsewhere first)"
)

got = nil
hint.explain("ENOENT: gone", "C:/zzz", function(m)
  got = m
end)
eq("non-EBUSY passes through", got, "ENOENT: gone")

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
