---@module 'filetree.util.confirm_typed'
---@brief The question before something is lost for good, at a moment the person did not pick.
---@description
--- Two steps, because it opens under hands that are typing for the tree:
---
---   1. the question with "Cancel" (focused) and one more button. It waits behind an open dialog and ignores letters
---      and digits right after it opens. The other button only leads on, so no key at all is dangerous here;
---   2. a line in which the word has to be typed. Anything else, an empty line or <Esc> is a no.
---
---   require("filetree.util.confirm_typed")("Delete a.txt for good?", "delete", function(yes) ... end)

local dialog = require("lib.nvim.ui.dialog")

---@param question string
---@param word string  What has to be typed; also the label of the second button.
---@param cb fun(yes: boolean)  Called once.
return function(question, word, cb)
  local on = word:sub(1, 1):upper() .. word:sub(2) .. " …"
  dialog.ask({
    question = question,
    -- the dialog gives every button a letter: not the first one, which the tree may delete with
    choices = "&Cancel\n" .. on:sub(1, 1) .. "&" .. on:sub(2),
    default = 1,
    kind = "danger",
    on_answer = function(choice)
      if choice ~= on then return cb(false) end
      dialog.input({ prompt = ('Type "%s" to go on: '):format(word) }, function(typed)
        cb(typed ~= nil and vim.trim(typed) == word)
      end)
    end,
  })
end
