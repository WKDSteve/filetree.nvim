---@module 'filetree.features.fileops.trash.asset_picker'
---@brief The checklist of the assets that would go with a document. It only lists and asks: nothing is deleted here.
---@description
---   Trash Test.md: 2 assets
---     [x] assets/a.png
---     [x] assets/b.png
---      -  assets/c.png   kept: referenced by other.md
---     ----
---     Trash file + 2 asset(s)        (for good: Delete file + 2 asset(s) permanently)
---     Back
---
--- `<CR>` ticks or unticks the asset of the row, or takes the row's action. A kept asset is shown with why it stays;
--- the cursor passes over it (a page at a time where there are more kept rows than the window holds) and `<CR>` does
--- nothing there. The list comes when a search and a dialog are done, under hands that may still be typing: for
--- `M.GRACE_MS` after it opens none of its keys is taken. `<Esc>`, `q` and "Back" lead back; a window that is closed
--- from outside or left is a cancel, as for the dialogs: what the list says was found then, and may not hold later.
--- A double click counts on a row of the list only. A resized editor gets the list laid out again, so that no name
--- is cut off. Exactly one of the three callbacks is called, once.
---
--- A list longer than the window says in its footer how many ticked assets were never in it ("12 more below"),
--- until each has been there. Nothing is locked: the confirm row counts them all.

local surface = require("ui.kit.surface")
local theme = require("ui.kit.theme")
local au = require("filetree.util.autocmd")
local ftpath = require("filetree.util.path")
local one_line = require("filetree.util.one_line")

local api = vim.api

local M = {}

--- Keys typed before the list was seen must not answer it (as `ui.kit.ask` does).
M.GRACE_MS = 500

-- How many referring files a kept row names.
local MAX_REFERRERS = 3

-- Where the lines after the first of a wrapped row start.
local INDENT = 8

local KEPT_HL = "Comment"

---@class Filetree.Trash.AssetPicker.Opts
---@field doc string                        The document that is to be deleted.
---@field assets FiletreeAssetCandidate[]   What may be ticked; all of it is, to begin with.
---@field kept FiletreeAssetCandidate[]     What stays, shown with why.
---@field permanent boolean                 Deleted for good, and said so.
---@field on_confirm fun(chosen: FiletreeAssetCandidate[])
---@field on_back fun()
---@field on_cancel fun()

---@class Filetree.Trash.AssetPicker.Row
---@field kind "asset"|"kept"|"sep"|"go"|"back"
---@field asset FiletreeAssetCandidate?
---@field checked boolean?
---@field label string?   Of an asset or kept row: the path, as shown.
---@field dir string?     Of a kept row: the folder its referrers are named from.
---@field first integer?  Its first line, 1-based; set by `layout`.
---@field last integer?   Its last line; more than `first` where it is wrapped.
---@field shown table<integer, boolean>?  Of an asset row: which of its lines have been in the window.
---@field seen boolean?   All of them have.

---`path` as seen from the folder of the document, in one line: `assets/a.png`, `../assets/b.png`.
---@param path string
---@param dir string
---@return string
local function short(path, dir)
  return one_line((ftpath.dot_relative(path, dir):gsub("^%./", "")))
end

---@param c FiletreeAssetCandidate
---@param dir string
---@return string
local function why_kept(c, dir)
  local by = c.referenced_by or {}
  if #by == 0 then return "unsure, " .. one_line(c.keep_reason or "it could not be checked") end
  local names = {}
  for i = 1, math.min(#by, MAX_REFERRERS) do
    names[i] = short(by[i], dir)
  end
  local more = #by - #names
  return "referenced by "
    .. table.concat(names, ", ")
    .. (more > 0 and (" and %d more"):format(more) or "")
end

---`text` in lines of at most `width` cells, cut at a space where there is a late one. Nothing is left out: two
---long names that differ only at one end must not look alike.
---@param text string
---@param width integer
---@return string[]
local function wrap(text, width)
  if vim.fn.strdisplaywidth(text) <= width then return { text } end
  local chars = vim.fn.split(text, "\\zs")
  local out, from = {}, 1
  while from <= #chars do
    local indent = #out == 0 and 0 or INDENT
    local used, to, space = indent, from - 1, nil
    while to < #chars do
      local w = vim.fn.strdisplaywidth(chars[to + 1])
      if used + w > width then break end
      to, used = to + 1, used + w
      if chars[to] == " " then space = to end
    end
    to = math.max(to, from)
    if to < #chars and space and space - from > (to - from) / 2 then to = space end
    out[#out + 1] = string.rep(" ", indent) .. table.concat(chars, "", from, to)
    from = to + 1
  end
  return out
end

---@param row Filetree.Trash.AssetPicker.Row
---@param ticked integer
---@param permanent boolean
---@return string
local function text_of(row, ticked, permanent)
  if row.kind == "asset" then
    return ("  [%s] %s"):format(row.checked and "x" or " ", row.label)
  elseif row.kind == "kept" then
    return ("   -  %s   kept: %s"):format(row.label, why_kept(row.asset, row.dir))
  elseif row.kind == "sep" then
    return "  ----"
  elseif row.kind == "back" then
    return "  Back"
  end
  if ticked == 0 then
    return permanent and "  Delete file only, permanently" or "  Trash file only"
  end
  if permanent then return ("  Delete file + %d asset(s) permanently"):format(ticked) end
  return ("  Trash file + %d asset(s)"):format(ticked)
end

---@param rows Filetree.Trash.AssetPicker.Row[]
---@param width integer
---@param permanent boolean
---@return string[] lines
---@return integer[] row_at  line → index of its row
local function layout(rows, width, permanent)
  local ticked = 0
  for _, row in ipairs(rows) do
    if row.checked then ticked = ticked + 1 end
  end
  local lines, row_at = {}, {}
  for i, row in ipairs(rows) do
    row.first = #lines + 1
    for _, line in ipairs(wrap(text_of(row, ticked, permanent), width)) do
      lines[#lines + 1] = line
      row_at[#lines] = i
    end
    row.last = #lines
  end
  return lines, row_at
end

---@param row Filetree.Trash.AssetPicker.Row
---@return boolean
local function selectable(row)
  return row.kind == "asset" or row.kind == "go" or row.kind == "back"
end

---Show the list.
---@param opts Filetree.Trash.AssetPicker.Opts
function M.open(opts)
  local dir = ftpath.parent(opts.doc)
  ---@type Filetree.Trash.AssetPicker.Row[]
  local rows = {}
  for _, c in ipairs(opts.assets) do
    rows[#rows + 1] =
      { kind = "asset", asset = c, checked = true, label = short(c.resolved, dir), shown = {} }
  end
  for _, c in ipairs(opts.kept) do
    rows[#rows + 1] = { kind = "kept", asset = c, label = short(c.resolved, dir), dir = dir }
  end
  rows[#rows + 1] = { kind = "sep" }
  rows[#rows + 1] = { kind = "go" }
  rows[#rows + 1] = { kind = "back" }

  local title = (" %s %s: %d asset%s "):format(
    opts.permanent and "Delete permanently" or "Trash",
    one_line(vim.fn.fnamemodify(opts.doc, ":t")),
    #opts.assets,
    #opts.assets == 1 and "" or "s"
  )

  local max_width ---@type integer
  local lines ---@type string[]
  local row_at ---@type integer[]
  ---Lay the rows out for the editor as it is now.
  ---@return integer width  of the window
  local function lay_out()
    max_width = math.max(20, vim.o.columns - 8)
    lines, row_at = layout(rows, max_width, opts.permanent)
    local width = vim.fn.strdisplaywidth(title)
    for _, line in ipairs(lines) do
      width = math.max(width, vim.fn.strdisplaywidth(line))
    end
    return math.min(width + 2, max_width + 2)
  end
  local width = lay_out()

  local surf = surface.open({
    modal = true,
    lines = lines,
    title = title,
    relative = "editor",
    width = width,
    height = #lines,
    enter = true,
    filetype = "filetree-asset-picker",
    wo = { cursorline = true },
  })
  if not surf then return opts.on_cancel() end

  local hl = api.nvim_get_option_value("winhighlight", { win = surf.winid })
  pcall(
    api.nvim_set_option_value,
    "winhighlight",
    hl
      .. (hl ~= "" and "," or "")
      .. "CursorLine:"
      .. theme.scoped_group(surf.winid, "KitSelection"),
    { win = surf.winid }
  )

  local ns = api.nvim_create_namespace("filetree_asset_picker")
  local function paint()
    api.nvim_buf_clear_namespace(surf.bufnr, ns, 0, -1)
    for line, i in ipairs(row_at) do
      if rows[i].kind == "kept" then
        api.nvim_buf_set_extmark(surf.bufnr, ns, line - 1, 0, { line_hl_group = KEPT_HL })
      end
    end
  end

  ---Cursor to `line`, scrolling no further than needed: a jump of a page would otherwise be centred, and the
  ---lines in between never be seen.
  ---@param line integer
  ---@param last integer?  Last line of a wrapped row, to be in view with it.
  local function to_line(line, last)
    local height = api.nvim_win_get_height(surf.winid)
    local top = vim.fn.line("w0", surf.winid)
    local bottom = math.min(math.max(last or line, line), line + height - 1)
    if bottom >= top + height then top = bottom - height + 1 end
    if line < top then top = line end
    api.nvim_win_call(surf.winid, function()
      vim.fn.winrestview({ lnum = line, col = 0, topline = top })
    end)
  end

  local done = false

  local noted = "" -- what the footer says
  ---Say how many ticked assets have not been in the window yet, from their first line to their last: they would
  ---be deleted unseen.
  local function note_unseen()
    if done or not surf:is_valid() then return end
    local top = vim.fn.line("w0", surf.winid)
    local bottom = vim.fn.line("w$", surf.winid)
    local above, below = 0, 0
    for _, row in ipairs(rows) do
      if row.kind == "asset" and not row.seen then
        for line = math.max(row.first, top), math.min(row.last, bottom) do
          row.shown[line - row.first + 1] = true
        end
        row.seen = vim.tbl_count(row.shown) == row.last - row.first + 1
        if not row.seen and row.checked then
          if row.first < top then
            above = above + 1
          else
            below = below + 1
          end
        end
      end
    end
    local parts = {}
    if above > 0 then parts[#parts + 1] = ("%d more above"):format(above) end
    if below > 0 then parts[#parts + 1] = ("%d more below"):format(below) end
    local text = #parts > 0 and (" %s "):format(table.concat(parts, ", ")) or ""
    if text == noted then return end
    noted = text
    -- a theme without a border has no place for it
    pcall(api.nvim_win_set_config, surf.winid, { footer = text, footer_pos = "right" })
  end

  ---@param callback function
  local function finish(callback, ...)
    if done then return end
    done = true
    surf:close()
    callback(...)
  end

  ---The editor was resized: the window would be clipped, and a long name with it.
  local function resize()
    if done or not surf:is_valid() then return end
    local at = row_at[api.nvim_win_get_cursor(surf.winid)[1]]
    local wanted = lay_out()
    surf:set_lines(lines)
    local height = math.max(1, math.min(#lines, vim.o.lines - 4))
    api.nvim_win_set_config(surf.winid, {
      relative = "editor",
      width = wanted,
      height = height,
      row = math.max(0, math.floor((vim.o.lines - height) / 2 - 1)),
      col = math.max(0, math.floor((vim.o.columns - wanted) / 2)),
    })
    paint()
    api.nvim_win_call(surf.winid, function()
      vim.fn.winrestview({ topline = 1 })
    end)
    to_line(rows[at].first, rows[at].last)
    -- the lines of a row are others now: what was seen only in part counts from the start
    for _, row in ipairs(rows) do
      if row.kind == "asset" and not row.seen then row.shown = {} end
    end
    note_unseen()
  end

  local group = au.group("filetree_asset_picker_" .. surf.winid, true)
  au.create("VimResized", resize, { group = group, record = false })
  -- `G`, `<C-d>` and the like scroll without a mapping of the list
  au.create(
    "WinScrolled",
    note_unseen,
    { group = group, pattern = tostring(surf.winid), record = false }
  )
  au.create("CursorMoved", note_unseen, { group = group, buffer = surf.bufnr, record = false })
  -- Left open behind another window it could be answered at any time, about files that have changed since.
  au.create("WinLeave", function()
    if done then return end
    done = true
    -- later: no window may be closed from within this event
    vim.schedule(function()
      surf:close()
      opts.on_cancel()
    end)
  end, { group = group, buffer = surf.bufnr, record = false })

  -- `:q`, `<C-w>c`, or another float taking its place
  surf:on_close(function()
    au.del_group(group)
    if done then return end
    done = true
    vim.schedule(opts.on_cancel)
  end)

  local function activate()
    if done then return end
    local row = rows[row_at[api.nvim_win_get_cursor(surf.winid)[1]]]
    if row.kind == "asset" then
      row.checked = not row.checked
      local view = vim.fn.winsaveview()
      lines, row_at = layout(rows, max_width, opts.permanent)
      surf:set_lines(lines)
      vim.fn.winrestview(view)
      paint()
      note_unseen()
    elseif row.kind == "go" then
      local chosen = {}
      for _, r in ipairs(rows) do
        if r.checked then chosen[#chosen + 1] = r.asset end
      end
      finish(opts.on_confirm, chosen)
    elseif row.kind == "back" then
      finish(opts.on_back)
    end
  end

  ---To the next row that can be taken. Kept rows further apart than the window is high are paged through instead,
  ---so that every one of them comes into view.
  ---@param delta 1|-1
  local function move(delta)
    local line = api.nvim_win_get_cursor(surf.winid)[1]
    local i = row_at[line] + delta
    while rows[i] and not selectable(rows[i]) do
      i = i + delta
    end
    local target = rows[i] and rows[i].first or (delta > 0 and #lines or 1)
    local page = math.max(1, api.nvim_win_get_height(surf.winid) - 1)
    if math.abs(target - line) > page then target = line + delta * page end
    to_line(target, rows[row_at[target]].last)
  end

  local opened = vim.uv.hrtime()
  ---@param lhs string[]
  ---@param rhs fun()
  local function map(lhs, rhs)
    for _, key in ipairs(lhs) do
      vim.keymap.set("n", key, function()
        if vim.uv.hrtime() - opened < M.GRACE_MS * 1e6 then return end
        rhs()
      end, { buffer = surf.bufnr, nowait = true, silent = true })
    end
  end
  map({ "<CR>", "<kEnter>" }, activate)
  -- A mapping for the mouse is looked up in the current buffer, wherever the click lands: a double click on the
  -- status line, the command line or the border must not take the row under the cursor.
  map({ "<2-LeftMouse>" }, function()
    local click = vim.fn.getmousepos()
    if click.winid ~= surf.winid or click.line < 1 then return end
    api.nvim_win_set_cursor(surf.winid, { click.line, 0 })
    activate()
  end)
  map({ "<Esc>", "q", "<RightMouse>" }, function()
    finish(opts.on_back)
  end)
  map({ "j", "<Down>", "<ScrollWheelDown>" }, function()
    move(1)
  end)
  map({ "k", "<Up>", "<ScrollWheelUp>" }, function()
    move(-1)
  end)

  paint()
  -- the first asset, and the way out where nothing can be ticked
  local start = #opts.assets > 0 and rows[1] or rows[#rows]
  to_line(start.first, start.last)
  note_unseen()
end

return M
