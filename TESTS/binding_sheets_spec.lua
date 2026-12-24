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
  ["no sheet yet"] = {
    "binding:<Tab>",
    "binding:<CR>",
    "binding:<Esc>",
    "binding:+",
    "binding:/",
    "binding:?",
    "binding:B",
    "binding:C",
    "binding:D",
    "binding:H",
    "binding:I",
    "binding:L",
    "binding:MM",
    "binding:MI",
    "binding:MR",
    "binding:ML",
    "binding:O",
    "binding:R",
    "binding:W",
    "binding:[e",
    "binding:[R",
    "binding:[a",
    "binding:[F",
    "binding:[f",
    "binding:[s",
    "binding:[g",
    "binding:<leader>.",
    "binding:<leader>sp",
    "binding:<leader>fd",
    "binding:<leader>od",
    "binding:<leader>og",
    "binding:<leader>sO",
    "binding:<leader>so",
    "binding:]b",
    "binding:]R",
    "binding:]a",
    "binding:]F",
    "binding:]f",
    "binding:]s",
    "binding:]g",
    "binding:e",
    "binding:f",
    "binding:go",
    "binding:gP",
    "binding:gM",
    "binding:gy",
    "binding:gs",
    "binding:gp",
    "binding:gb",
    "binding:h",
    "binding:l",
    "binding:o",
    "binding:q",
    "binding:rq",
    "binding:st",
    "binding:sv",
    "binding:sg",
    "binding:sw",
    "binding:tg",
    "binding:tf",
    "binding:w",
    "binding:z",
    "binding:<PageDown>",
    "binding:<PageUp>",
    "binding:<S-Tab>",
    "binding:<4-RightMouse>",
    "binding:<3-RightMouse>",
    "binding:<2-RightMouse>",
    "binding:<C-CR>",
    "binding:<C-P>",
    "binding:<C-N>",
    "binding:<S-CR>",
    "binding:<M-C-CR>",
    "binding:<C-C>",
    "binding:<LeftMouse>",
    "binding:<2-LeftMouse>",
    "binding:gd",
    "binding:gB",
    "binding:<leader>:",
    "binding:<leader>;",
    "binding:<M-r>",
    "binding:<M-l>",
    "binding:<M-f>",
    "binding:<M-c>",
    "command:Filetree action",
    "command:Filetree breadcrumbs update",
    "command:Filetree clipfiles",
    "command:Filetree collapse",
    "command:Filetree copy absolute",
    "command:Filetree copy absolute_raw",
    "command:Filetree copy buffer_relative",
    "command:Filetree copy dirname",
    "command:Filetree copy env_rooted",
    "command:Filetree copy line",
    "command:Filetree copy name",
    "command:Filetree copy pick",
    "command:Filetree copy project_relative",
    "command:Filetree copy project_root",
    "command:Filetree copy relative",
    "command:Filetree copy stem",
    "command:Filetree copy uri",
    "command:Filetree cwd forget",
    "command:Filetree cwd here",
    "command:Filetree cwd lock",
    "command:Filetree cwd mode",
    "command:Filetree cwd scope",
    "command:Filetree cwd status",
    "command:Filetree cwd toggle",
    "command:Filetree cwd unlock",
    "command:Filetree diff close",
    "command:Filetree diff marked",
    "command:Filetree exec",
    "command:Filetree exec cmdline",
    "command:Filetree exec terminal",
    "command:Filetree filelist dirs abs",
    "command:Filetree filelist dirs rel",
    "command:Filetree filelist files abs",
    "command:Filetree filelist files rel",
    "command:Filetree filelist save",
    "command:Filetree filter",
    "command:Filetree filter clear",
    "command:Filetree find",
    "command:Filetree git refresh",
    "command:Filetree grep",
    "command:Filetree handles",
    "command:Filetree health",
    "command:Filetree hooks clear",
    "command:Filetree hooks events",
    "command:Filetree info",
    "command:Filetree info close",
    "command:Filetree keys",
    "command:Filetree mdlink",
    "command:Filetree mdlink insert",
    "command:Filetree mdlink marked",
    "command:Filetree mdlink recursive",
    "command:Filetree open",
    "command:Filetree open app",
    "command:Filetree open pick",
    "command:Filetree open system",
    "command:Filetree openas badd",
    "command:Filetree openas split",
    "command:Filetree openas tabnew",
    "command:Filetree openas vsplit",
    "command:Filetree quickpick",
    "command:Filetree quickpick cancel",
    "command:Filetree quickpick cwd",
    "command:Filetree require",
    "command:Filetree require relative",
    "command:Filetree resize",
    "command:Filetree reveal",
    "command:Filetree reveal pause",
    "command:Filetree reveal resume",
    "command:Filetree search",
    "command:Filetree search clear",
    "command:Filetree session clear",
    "command:Filetree session restore",
    "command:Filetree session save",
    "command:Filetree size refresh",
    "command:Filetree sort",
    "command:Filetree sort reverse",
    "command:Filetree source",
    "command:Filetree source debug",
    "command:Filetree source next",
    "command:Filetree source pick",
    "command:Filetree source prev",
    "command:Filetree toggle",
    "command:Filetree traverse down",
    "command:Filetree traverse goto",
    "command:Filetree traverse up",
    "command:Filetree watcher enter",
    "command:Filetree watcher exit",
    "command:Filetree wholocks",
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
