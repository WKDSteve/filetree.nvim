-- TESTS/binding_sheets_spec.lua -- every key and every command of the own tree has a sheet that presses it.
--
--   nvim --clean --headless -u NONE -l TESTS/binding_sheets_spec.lua
--
-- The keys and commands are read from what is bound with every feature on (`binding_surface.lua`), so a new one is red
-- here until a sheet of TESTS/sheets/ presses it and the entry of its functionality in `sheets/features.lua` names it
-- in `surface` -- or until it stands in `LEFT_OUT` below, with the reason. An entry there that has a sheet by now, or
-- that is no longer bound, is red as well.

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")
local surface =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/binding_surface.lua")

---@type table<string, string[]>  Why there is no sheet -> the ids.
local LEFT_OUT = {
  ["bound only with gitsuite.nvim, which does the work"] = {
    "binding:gd",
    "binding:gB",
  },
  ["runs in a terminal of terminal.nvim, which is not there in a sheet"] = {
    "command:Filetree exec terminal",
  },
  ["cannot be typed: while the mode is on, `:` is one of its letters; `<Esc>` ends it"] = {
    "command:Filetree quickpick cancel",
  },
}

vim.fn.mkdir(t.path("repo/.git"), "p")
local sheets = surface.sheets()
local reasons, bound = {}, {}
for reason, ids in pairs(LEFT_OUT) do
  for _, id in ipairs(ids) do
    reasons[id] = reason
  end
end

local missing, not_needed, gone = {}, {}, {}
for _, entry in ipairs(surface.collect(t.path("repo"))) do
  bound[entry.id] = true
  local has = #surface.pressed_by(entry, sheets) > 0
  if not has and not reasons[entry.id] then missing[#missing + 1] = entry.id end
  if has and reasons[entry.id] then not_needed[#not_needed + 1] = entry.id end
end
for id in pairs(reasons) do
  if not bound[id] then gone[#gone + 1] = id end
end

t.eq("the keys and commands are found", vim.tbl_count(bound) > 200, true)
t.eq("every key and command has a sheet that presses it", missing, {})
t.eq("... those in LEFT_OUT have none", not_needed, {})
t.eq("... and are bound", gone, {})
t.finish("binding_sheets_spec")
