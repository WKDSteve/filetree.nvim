-- TESTS/refs_unused_guard_spec.lua -- what `:Filetree refs unused` sends to the trash when the trash does not ask:
-- only files of the list, as they were when it was made, and still unused. Checked behind every picker, the trash
-- program is a stand-in.
--
--   nvim --clean --headless -u NONE -l TESTS/refs_unused_guard_spec.lua
-- Two searches for each of 26 lists, every one a program: 64 s on a Windows machine without an idle core.
-- @timeout case=240000 file=240000

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

local platform = require("filetree.features.fileops.trash.platform")
local trash = require("filetree.features.fileops.trash")
local refs = require("filetree.refs")
local refs_picker = require("filetree.util.refs_picker")
local report = require("filetree.refs.report")

-- the check before the trash is a search of its own: a program, slow on a busy machine
local checks, handed = 0, 0
local usage = require("filetree.refs.usage")
local count = usage.count
usage.count = function(files, opts, cb)
  return count(files, opts, function(...)
    cb(...)
    checks = checks + 1
  end)
end
local delete_paths = report.delete_paths
report.delete_paths = function(paths)
  handed = #paths
  delete_paths(paths)
end

local sent = {}
platform.available = function()
  return true
end
platform.send = function(path, cb)
  sent[#sent + 1] = vim.fs.basename(path)
  cb({ ok = true })
end
platform.send_batch = function(paths, cb)
  cb(vim.tbl_map(function(path)
    sent[#sent + 1] = vim.fs.basename(path)
    return { ok = true }
  end, paths))
end
trash.setup({ enabled = true, confirm = false }, t.adapter)
require("filetree").feature = function(name)
  return name == "trash" and trash or nil
end

-- Telescope and fzf-lua, as far as the list of references uses them: `chosen` is what they hand back
local chosen ---@type fun(refs: table[]): table[]
local rows, confirm
local picker = {}
function picker.get_multi_selection()
  return vim.tbl_map(function(ref)
    return { value = ref }
  end, chosen(rows))
end
function picker.get_selection() end
function picker._get_prompt()
  return ""
end
local telescope = {
  ["telescope"] = {},
  ["telescope.pickers"] = {
    new = function(_, opts)
      return {
        find = function()
          opts.attach_mappings(1, function() end)
        end,
      }
    end,
  },
  ["telescope.finders"] = {
    new_table = function(opts)
      rows = opts.results
    end,
  },
  ["telescope.config"] = {
    values = { generic_sorter = function() end, grep_previewer = function() end },
  },
  ["telescope.actions"] = {
    close = function() end,
    select_default = {
      replace = function(_, fn)
        confirm = fn
      end,
    },
  },
  ["telescope.actions.state"] = {
    get_current_picker = function()
      return picker
    end,
  },
}
for name, mod in pairs(telescope) do
  package.loaded[name] = mod
end
package.loaded["fzf-lua"] = {
  fzf_exec = function(lines, opts)
    rows = {}
    for _, line in ipairs(lines) do
      rows[#rows + 1] = { file = line:match("^(.-):1:1:"), line = line }
    end
    confirm = function()
      opts.actions.default(vim.tbl_map(function(row)
        return row.line or (row.file .. ":1:1:" .. row.file)
      end, chosen(rows)))
    end
  end,
}

---What reaches the trash once `choose` is confirmed in the list of unused files of a fresh project.
---@param prefer string  the picker
---@param choose fun(refs: table[]): table[]
---@param meanwhile fun()?  what happens while the list is open
---@return string[]
local function trashed(prefer, choose, meanwhile)
  vim.fn.delete(t.path("p"), "rf")
  vim.fn.mkdir(t.path("p/.git"), "p")
  t.put("p/doc.md", { "![u](assets/used.png)" })
  for _, name in ipairs({ "a.png", "b.png", "c.png", "used.png" }) do
    t.put("p/assets/" .. name, { name })
  end
  refs.setup({ providers = { markdown = true }, picker = prefer })
  sent, rows, confirm, chosen, t.said = {}, nil, nil, choose, {}
  report.unused(t.path("p/assets"))
  vim.wait(20000, function()
    return prefer == "quickfix" and #vim.fn.getqflist() > 0 or confirm ~= nil
  end, 5)
  if meanwhile then meanwhile() end
  checks, handed = 0, 0
  if prefer == "quickfix" then
    rows = vim.tbl_map(function(item)
      return { file = vim.api.nvim_buf_get_name(item.bufnr) }
    end, vim.fn.getqflist())
    vim.fn.setqflist(
      vim.tbl_map(function(ref)
        return { filename = ref.file, lnum = 1 }
      end, choose(rows)),
      "r"
    )
    refs_picker.qf_confirm()
    vim.fn.setqflist({}, "r")
  else
    confirm()
  end
  vim.wait(20000, function()
    return checks > 0 and #sent >= handed
  end, 5)
  table.sort(sent)
  return sent
end

local function all(list)
  return list
end
---The files with these names, and one that is not in the list.
local function with_foreign(list)
  return { list[1], { file = t.path("p/assets/used.png"), line = 1 }, list[2] }
end

for _, prefer in ipairs({ "telescope", "fzf-lua", "quickfix" }) do
  t.eq(prefer .. ": what is chosen is trashed", trashed(prefer, all), { "a.png", "b.png", "c.png" })
  t.eq(
    prefer .. ": a file that is not in the list is not",
    trashed(prefer, with_foreign),
    { "a.png", "b.png" }
  )
  t.eq(
    prefer .. ": one that is referenced by now is not",
    trashed(prefer, all, function()
      t.put("p/new.md", { "![b](assets/b.png)" })
    end),
    { "a.png", "c.png" }
  )
  t.eq(prefer .. ": and is named", t.heard("b.png (referenced by now)"), true)
  t.eq(
    prefer .. ": one that was replaced by a link is not",
    trashed(prefer, all, function()
      vim.uv.fs_unlink(t.path("p/assets/a.png"))
      -- no symlinks for this user (Windows): another file in its place is the same case
      if not vim.uv.fs_symlink(t.path("p/assets/used.png"), t.path("p/assets/a.png")) then
        t.put("p/assets/a.png", { "something else" })
      end
    end),
    { "b.png", "c.png" }
  )
  t.eq(
    prefer .. ": one that has a new content is not",
    trashed(prefer, all, function()
      t.put("p/assets/c.png", { "written anew" })
    end),
    { "a.png", "b.png" }
  )
  t.eq(
    prefer .. ": nor what took the name of one that was renamed",
    trashed(prefer, all, function()
      vim.uv.fs_rename(t.path("p/assets/a.png"), t.path("p/assets/kept.png"))
      vim.uv.fs_rename(t.path("p/assets/used.png"), t.path("p/assets/a.png"))
    end),
    { "b.png", "c.png" }
  )
  t.eq(
    prefer .. ": one that is gone is named, the others go",
    trashed(prefer, all, function()
      vim.uv.fs_unlink(t.path("p/assets/a.png"))
    end),
    { "b.png", "c.png" }
  )
  t.eq(prefer .. ": and it says so", t.heard("a.png (no longer there)"), true)
end

-- the check itself, without a filter of the picker before it
refs_picker.pick = function(list, _, on_confirm)
  rows = list
  confirm = function()
    on_confirm(chosen(list))
  end
end
t.eq(
  "any picker: a foreign file and one chosen twice",
  trashed("any", function(list)
    return { list[1], list[1], { file = t.path("p/doc.md") }, {}, list[3] }
  end),
  { "a.png", "c.png" }
)
t.eq("any picker: the foreign one is named", t.heard("doc.md (not in the list)"), true)
t.eq(
  "any picker: a search that is cut short sends nothing",
  trashed("any", all, function()
    local scan = require("filetree.refs.scan")
    local real = scan.candidates
    scan.candidates = function(_, _, _, _, cb)
      scan.candidates = real
      cb({}, true)
    end
  end),
  {}
)

vim.cmd.cd("/")
t.finish("refs_unused_guard_spec")
