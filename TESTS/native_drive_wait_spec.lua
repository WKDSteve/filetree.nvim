-- TESTS/native_drive_wait_spec.lua -- the waits of the bench (`native_drive.lua`) on a machine that holds
-- the editor up: what is due by then still counts as having happened, and what never happens still
-- ends the wait with a no.
--
--   nvim --clean --headless -u NONE -l TESTS/native_drive_wait_spec.lua

local T = dofile(
  vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/native_drive.lua"
)({ name = "native_drive_wait_spec" })

---Hold the editor up for longer than the waits below last, as soon as they wait.
local function hold_up()
  vim.defer_fn(function()
    vim.uv.sleep(1500)
  end, 5)
end

local done = false
hold_up()
vim.defer_fn(function()
  done = true
end, 40)
T.ok(
  "a timer that ran out while the editor was held up is waited for",
  T.wait(function()
    return done
  end, 1000)
)

done = false
hold_up()
vim.defer_fn(function()
  done = true
end, 40)
T.settle(1000)
T.ok("... and a settle sees it too", done)

local t0 = vim.uv.hrtime()
T.eq(
  "what never happens ends the wait with a no",
  T.wait(function()
    return false
  end, 1000),
  false
)
T.ok("... after the time asked for, not before", (vim.uv.hrtime() - t0) / 1e6 >= 900)

T.finish()
