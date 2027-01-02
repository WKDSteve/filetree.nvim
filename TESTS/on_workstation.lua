-- TESTS/on_workstation.lua -- may this test start a built program here? Not a spec: `dofile` gives true on the machine
-- where nothing native runs (NVIM_MACHINE_ROLE=workstation), or where the role is a typo.
--
-- Not `vim.env.NVIM_MACHINE_ROLE`: the runner of testing.nvim does not hand that on, a child editor carries the user's
-- value as TESTING_OUTER_NVIM_MACHINE_ROLE. `testing.machine` reads both; without testing.nvim (a spec started by hand
-- with `nvim -l`) they are read here.
local ok, machine = pcall(require, "testing.machine")
if ok then return machine.is_workstation() ~= false end
local role = vim.env.NVIM_MACHINE_ROLE or vim.env.TESTING_OUTER_NVIM_MACHINE_ROLE or ""
role = vim.trim(role):lower()
return role ~= "" and role ~= "default"
