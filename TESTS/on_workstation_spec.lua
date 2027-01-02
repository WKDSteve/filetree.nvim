-- TESTS/on_workstation_spec.lua -- the tests that start the built helper stay away from the workstation, also where
-- the runner of testing.nvim carries the role as TESTING_OUTER_NVIM_MACHINE_ROLE only. Each of them runs in an editor
-- of its own with that role; the "program" they are given is Neovim, so nothing native starts when a guard is gone.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
local ROLES = { "NVIM_MACHINE_ROLE", "TESTING_OUTER_NVIM_MACHINE_ROLE" }

local function eq(got, want, what)
  assert(
    vim.deep_equal(got, want),
    ("%s: expected %s, got %s"):format(what, vim.inspect(want), vim.inspect(got))
  )
end

---Run `fn` with the two variables as given (nil: not set).
local function with_roles(own, outer, fn)
  local saved = {}
  for i, name in ipairs(ROLES) do
    saved[i] = vim.env[name]
  end
  vim.env[ROLES[1]], vim.env[ROLES[2]] = own, outer
  local ok, got = pcall(fn)
  for i, name in ipairs(ROLES) do
    vim.env[name] = saved[i]
  end
  assert(ok, got)
  return got
end

local function asked()
  return dofile(root .. "/TESTS/on_workstation.lua")
end

-- with testing.nvim, and without it (a spec started by hand)
local machine, preload = package.loaded["testing.machine"], package.preload["testing.machine"]
for _, without in ipairs({ false, true }) do
  if without then
    package.loaded["testing.machine"] = nil
    package.preload["testing.machine"] = function()
      error("no testing.nvim here")
    end
  end
  local how = without and "without testing.nvim" or "with testing.nvim"
  local got = {
    with_roles(nil, nil, asked),
    with_roles("default", nil, asked),
    with_roles(nil, "default", asked),
    with_roles("workstation", nil, asked),
    with_roles(nil, " Workstation ", asked),
    with_roles(nil, "workstaton", asked),
  }
  package.loaded["testing.machine"], package.preload["testing.machine"] = machine, preload
  eq(got, { false, false, false, true, true, true }, how)
end

-- the specs
for _, name in ipairs({
  "native_helper_spec",
  "native_helper_index_spec",
  "native_helper_index_budget_spec",
}) do
  local run = with_roles(nil, "workstation", function()
    return vim
      .system({ vim.v.progpath, "--clean", "--headless", "-u", "NONE", "-l", root .. "/TESTS/" .. name .. ".lua" }, {
        text = true,
        cwd = root,
        env = { FILETREE_HELPER_TEST = vim.v.progpath },
      })
      :wait(60000)
  end)
  local said = (run.stdout or "") .. (run.stderr or "")
  eq(said:find("workstation: nothing native is started here", 1, true) ~= nil, true, name .. "\n" .. said:sub(-600))
end

-- the sheet: one of its conditions is not met there
local sheet = dofile(root .. "/TESTS/sheets/helper-real-linux.sheet.lua")
local function refused()
  local reasons = {}
  for _, need in ipairs(sheet.requires) do
    if need.reason:find("workstation", 1, true) and not assert(loadstring("return " .. need.lua))() then
      reasons[#reasons + 1] = need.reason
    end
  end
  return #reasons
end
eq(with_roles(nil, "workstation", refused), 1, "the sheet on the workstation")
eq(with_roles(nil, nil, refused), 0, "the sheet elsewhere")

-- a new test that takes the built program has to ask as well
for path, kind in vim.fs.dir(root .. "/TESTS", { depth = 3 }) do
  if kind == "file" and path:find("%.lua$") and path ~= "on_workstation_spec.lua" then
    local text = table.concat(vim.fn.readfile(root .. "/TESTS/" .. path), "\n")
    if text:find("env%.FILETREE_HELPER_TEST") then
      eq(text:find("on_workstation.lua", 1, true) ~= nil, true, path .. " asks TESTS/on_workstation.lua")
    end
  end
end
