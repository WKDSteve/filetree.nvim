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
--- that may be typing for the tree: it waits behind an open dialog, ignores letters and digits right after it opens,
--- and `d` is no button's key.

local dialog = require("lib.nvim.ui.dialog")

---`choices` as the dialog takes them with a key marked for each: the first free letter that neither moves nor cancels
---there (h, l, q) nor deletes in the tree (d). "Yes" and "No" keep y and n.
---@param choices string[]
---@return string
local function without_d(choices)
  local used, out = { d = true, h = true, l = true, q = true, y = true, n = true }, {}
  for i, label in ipairs(choices) do
    local at
    if not label:find("^Yes%f[%A]") and not label:find("^No%f[%A]") then
      for col = 1, #label do
        local key = label:sub(col, col):lower()
        if key:find("%a") and not used[key] then
          used[key], at = true, col
          break
        end
      end
    end
    local before, after = label:sub(1, (at or 1) - 1), label:sub(at or 1)
    out[i] = before:gsub("&", "&&") .. (at and "&" or "") .. after:gsub("&", "&&")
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
    choices = opts.unprompted and without_d(choices) or choices,
    default = opts.default,
    on_answer = function(choice)
      on_choice(choice) -- the dialog also passes the button's index: the contract here is the label only
    end,
  })
end
