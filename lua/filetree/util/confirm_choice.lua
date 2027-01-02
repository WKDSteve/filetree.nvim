---@module 'filetree.util.confirm_choice'
---@brief Multi-choice button confirm (≤4 options) — a wrapper of the shared dialog for
--- the "Update refs / Inspect first / Leave as-is (/ Cancel)"-style choosers
--- that used to render as a vertical `filetree.util.select` list. Buttons read
--- better than a list once the option count is small and fixed.
---@description
---   require("filetree.util.confirm_choice")(
---     "3 ref(s) to old.lua",
---     { "Update all refs", "Inspect first", "Leave as-is" },
---     function(choice) ... end   -- choice is one of the strings above, or nil
---   )                            -- if the dialog was dismissed (Esc/q)
---
--- With `{ unprompted = true }` as the fourth argument it is a question that comes when some work is done, under hands
--- that may be typing for the tree: it waits behind an open dialog and ignores letters and digits right after it opens.
---
--- The key of every button is marked here, not left to the dialog, so that it is the same with any lib.nvim: the way
--- out ("Cancel", "Abbrechen", "No", "Nein") takes its first letter before any other button, and `d` (deletes in the
--- tree), `h`, `l` and `q` are no button's key, in every dialog of this module.

local dialog = require("lib.nvim.ui.dialog")

--- First words of a button that changes nothing: the list lib.nvim's dialog uses for the way out.
local WAY_OUT = { "cancel", "abbrechen", "no", "nein" }

---@param label string
---@return boolean
local function is_way_out(label)
  local lower = label:lower()
  for _, word in ipairs(WAY_OUT) do
    if lower:find("^" .. word .. "%f[%A]") then return true end
  end
  return false
end

---`choices` as the dialog takes them with a key marked for each: the first letter of its label that is free. The ways
---out choose first, so no other button gets their first letter. h, l and q move or cancel there, d deletes in the
---tree. "y" and "n" are the dialog's own for "Yes" and "No", which therefore stay unmarked for "Yes".
---@param choices string[]
---@return string
local function with_keys(choices)
  local used, at = { d = true, h = true, l = true, q = true }, {}

  ---@param i integer
  ---@param label string
  local function mark(i, label)
    for col = 1, #label do
      local key = label:sub(col, col):lower()
      if key:find("%a") and not used[key] then
        used[key], at[i] = true, col
        return
      end
    end
  end

  for i, label in ipairs(choices) do
    if is_way_out(label) then mark(i, label) end
  end
  used.y, used.n = true, true
  for i, label in ipairs(choices) do
    if not is_way_out(label) and not label:find("^Yes%f[%A]") then mark(i, label) end
  end

  local out = {}
  for i, label in ipairs(choices) do
    local col = at[i]
    local before, after = label:sub(1, (col or 1) - 1), label:sub(col or 1)
    out[i] = before:gsub("&", "&&") .. (col and "&" or "") .. after:gsub("&", "&&")
  end
  return table.concat(out, "\n")
end

---@param question string
---@param choices string[]
---@param on_choice fun(choice: string|nil)
---@param opts? { unprompted?: boolean, default?: integer }  `default`: the focused button, else a cancel, else the first
return function(question, choices, on_choice, opts)
  opts = opts or {}
  local ask = opts.unprompted and dialog.ask or dialog.confirm
  ask({
    question = question,
    choices = with_keys(choices),
    default = opts.default,
    on_answer = function(choice)
      ---@cast choice string?
      on_choice(choice) -- the dialog also passes the button's index: the contract here is the label only
    end,
  })
end
