-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/refs_assets_safety_spec.lua -- the cascade delete of linked assets never takes one it cannot
-- prove to be an orphan: a reference search that was cut short or could not read a file or a folder, a
-- link leading outside the assets folder, an asset that changed after it was checked. No trash program
-- runs: guard and platform are stand-ins that move into a folder `bin` of the scratch folder.
--
--   nvim --clean --headless -u NONE -l TESTS/refs_assets_safety_spec.lua

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

vim.fn.mkdir(t.path("bin"), "p")
local binned = 0
local when_sent ---@type fun(path: string)?
local function into_bin(path)
  if when_sent then when_sent(path) end
  binned = binned + 1
  local ok = vim.uv.fs_rename(path, t.path(("bin/%d-%s"):format(binned, vim.fs.basename(path))))
  return { ok = ok == true }
end
package.loaded["filetree.features.fileops.trash.platform"] = {
  available = function()
    return true
  end,
  send = function(path, cb)
    cb(into_bin(path))
  end,
}
package.loaded["filetree.features.fileops.trash.guard"] = {
  send = function(paths, cb)
    cb(vim.tbl_map(into_bin, paths))
  end,
}
local when_asked ---@type fun()?
local questions = {} ---@type string[]
package.loaded["filetree.util.confirm"] = function(opts)
  questions[#questions + 1] = opts.question
  if when_asked then when_asked() end
  opts.on_choice(true)
end

local refs = require("filetree.refs")
local scan = require("filetree.refs.scan")
local trash = require("filetree.features.fileops.trash")

local function setup_refs(extra)
  refs.setup(vim.tbl_deep_extend("force", {
    outgoing_assets = { enabled = true, on_delete = "auto" },
  }, extra or {}))
end
setup_refs()

---A project `name` with `doc.md` linking `assets/shot.png`, and whatever `more` adds.
local function project(name, more)
  t.put(name .. "/.luarc.json", { "{}" })
  t.put(name .. "/assets/shot.png", { "PNG" })
  t.put(name .. "/doc.md", { "![shot](assets/shot.png)" })
  for rel, lines in pairs(more or {}) do
    t.put(name .. "/" .. rel, lines)
  end
end

---The classification of `doc`: the names offered, the names kept and their reasons.
---@param doc string
---@param opts? table
local function classify(doc, opts)
  local found
  refs.outgoing_assets(t.path(doc), opts, function(candidates)
    found = candidates
  end)
  assert(
    vim.wait(20000, function()
      return found ~= nil
    end, 5),
    "no classification"
  )
  local deletable, kept = refs.assets.split(found)
  local why = {}
  for _, c in ipairs(kept) do
    why[#why + 1] = c.keep_reason or "referenced"
  end
  return {
    offered = refs.assets.basenames(deletable),
    kept = refs.assets.basenames(kept),
    why = table.concat(why, "; "),
    candidates = found,
  }
end

local function offered_and_kept(r)
  return { r.offered, r.kept }
end
local KEPT = { {}, { "shot.png" } }
local OFFERED = { { "shot.png" }, {} }

---Both searches: ripgrep as installed, and the walk that stands in without it.
local function without_rg(fn)
  local real = scan.rg_binary
  scan.rg_binary = function()
    return t.path("no-such-rg")
  end
  local out = fn()
  scan.rg_binary = real
  return out
end

-- ── the positive control ──────────────────────────────────────────────────────
project("plain")
t.eq("an orphan is offered", offered_and_kept(classify("plain/doc.md")), OFFERED)
t.eq(
  "... without ripgrep too",
  offered_and_kept(without_rg(function()
    return classify("plain/doc.md")
  end)),
  OFFERED
)

-- ── a search that was cut short ───────────────────────────────────────────────
project("capped", { ["other.md"] = { "![shot](assets/shot.png)" } })
setup_refs({ scan = { max_files = 0 } })
local r = without_rg(function()
  return classify("capped/doc.md")
end)
t.eq("the cap cut the search short: kept", offered_and_kept(r), KEPT)
t.eq("... with the reason", r.why:find("could not look everywhere", 1, true) ~= nil, true)
t.eq("... and it counts as not safe for other callers", r.candidates[1].still_referenced, true)
setup_refs({ scan = { max_files = 5000 } })

-- ── a referrer that cannot be read ────────────────────────────────────────────
project("locked", { ["other.md"] = { "![shot](assets/shot.png)" } })
local real_lines_of = scan.lines_of
scan.lines_of = function(file)
  if file:find("locked/other.md", 1, true) then return nil end
  return real_lines_of(file)
end
r = classify("locked/doc.md")
t.eq("an unreadable file: kept", offered_and_kept(r), KEPT)
t.eq("... the reason names it", r.why:find("other.md", 1, true) ~= nil, true)
scan.lines_of = real_lines_of

-- a stat that fails for another reason than "nothing there" is no dangling link
local real_stat = vim.uv.fs_stat
vim.uv.fs_stat = function(path)
  if path == "/no/access" then return nil, "EACCES: permission denied", "EACCES" end
  return real_stat(path)
end
t.eq("no permission is not gone", scan.is_gone("/no/access"), false)
t.eq("nothing there is gone", scan.is_gone(t.path("nothing-here")), true)
t.eq(
  "rg could not stat a file for want of permission: its answer is not whole",
  scan.rg_open_errors("rg: /no/access: Permission denied (os error 13)"),
  nil
)
vim.uv.fs_stat = real_stat

-- ── a folder that cannot be listed ────────────────────────────────────────────
project("shut", { ["sub/other.md"] = { "nothing of interest" } })
local real_system = vim.system
---`rg` answers `stdout` and says it could not open the folder `sub`.
local function rg_meets_a_shut_folder(stdout, fn)
  vim.system = function(argv, opts, on_exit)
    if argv[1] ~= scan.rg_binary() then return real_system(argv, opts, on_exit) end
    on_exit({
      code = 2,
      signal = 0,
      stdout = stdout,
      stderr = "rg: " .. t.path("shut/sub") .. ": Access is denied. (os error 5)\n",
    })
    return { kill = function() end }
  end
  local out = fn()
  vim.system = real_system
  return out
end
for _, case in ipairs({
  { name = "with other hits", stdout = t.path("shut/doc.md") .. "\n" },
  { name = "without any hit", stdout = "" },
}) do
  r = rg_meets_a_shut_folder(case.stdout, function()
    return classify("shut/doc.md")
  end)
  t.eq("rg met an unreadable folder, " .. case.name .. ": kept", offered_and_kept(r), KEPT)
end

local git = require("lib.nvim.git")
local real_run = git.run
git.run = function()
  return {
    ok = true,
    code = 0,
    stdout = "",
    stderr = "warning: could not open directory 'sub/': Permission denied\n",
  }
end
t.eq("git says it could not open a folder", select(2, scan.git_listing(t.path("shut"), 1000)), true)
git.run = real_run

local walker = require("lib.nvim.fs.collect_recursive")
local real_files = walker.files
walker.files = function(root, opts)
  return real_files(root, opts), { root .. "/sub: EACCES" }
end
r = without_rg(function()
  setup_refs({ scan = { respect_gitignore = false } })
  return classify("shut/doc.md")
end)
t.eq("the walk could not open a folder: kept", offered_and_kept(r), KEPT)
walker.files = real_files
setup_refs({ scan = { respect_gitignore = true } })

-- ── a provider that fails to plan ─────────────────────────────────────────────
local markdown = refs.registry.get("markdown")
local real_plan = markdown.plan
markdown.plan = function()
  error("boom")
end
project("noplan")
t.eq("no plan, no search: kept", offered_and_kept(classify("noplan/doc.md")), KEPT)
markdown.plan = real_plan

-- ── an asset outside the searched folder ──────────────────────────────────────
project("elsewhere")
vim.fn.mkdir(t.path("unrelated"), "p")
r = classify("elsewhere/doc.md", { root = t.path("unrelated") })
t.eq("outside the search root: kept", offered_and_kept(r), KEPT)
t.eq("... with the reason", r.why:find("outside the folder", 1, true) ~= nil, true)

-- ── the deleted file itself cannot be read ────────────────────────────────────
project("blinddoc")
scan.lines_of = function(file)
  if file:find("blinddoc/doc.md", 1, true) then return nil end
  return real_lines_of(file)
end
t.said = {}
r = classify("blinddoc/doc.md")
t.eq("an unreadable document: nothing offered", r.offered, {})
t.eq("... and it is said", t.heard("were not checked"), true)
t.said = {}
classify("blinddoc/no-such.md")
t.eq("a document that is not there: nothing to say", t.heard("were not checked"), false)
scan.lines_of = real_lines_of

-- ── a link that leads outside the assets folder ───────────────────────────────
project("linked", { ["doc.md"] = { "![a](assets/sub/pic.png)" } })
t.put("outside/pic.png", { "PNG" })
local junction =
  vim.uv.fs_symlink(t.path("outside"), t.path("linked/assets/sub"), { dir = true, junction = true })
if junction then
  r = classify("linked/doc.md")
  t.eq("a linked folder leading outside: kept", offered_and_kept(r), { {}, { "pic.png" } })
  t.eq("... with the reason", r.why:find("outside the assets folder", 1, true) ~= nil, true)
  t.eq("... the file behind it is there", t.cat("outside/pic.png"), "PNG")
  vim.uv.fs_unlink(t.path("linked/assets/sub"))
  if vim.uv.fs_lstat(t.path("linked/assets/sub")) then
    vim.uv.fs_rmdir(t.path("linked/assets/sub"))
  end
else
  print("  n/a  a linked folder: no symlinks or junctions here")
end

-- an assets folder that is itself a link: its content is inside it
t.put("shared-store/pic.png", { "PNG" })
project("rootlink", { ["doc.md"] = { "![a](media/pic.png)" } })
if
  vim.uv.fs_symlink(t.path("shared-store"), t.path("rootlink/media"), {
    dir = true,
    junction = true,
  })
then
  r = classify("rootlink/doc.md", { roots = { "media" } })
  t.eq("a linked assets root: its files are inside", r.offered, { "pic.png" })
  vim.uv.fs_unlink(t.path("rootlink/media"))
  if vim.uv.fs_lstat(t.path("rootlink/media")) then vim.uv.fs_rmdir(t.path("rootlink/media")) end
else
  print("  n/a  a linked assets root: no symlinks or junctions here")
end

-- ripgrep is told to leave a skipped folder alone, not only what is in it
local argvs = {}
vim.system = function(argv, opts, on_exit)
  if argv[1] == scan.rg_binary() then argvs[#argvs + 1] = table.concat(argv, " ") end
  return real_system(argv, opts, on_exit)
end
classify("plain/doc.md")
vim.system = real_system
local pruned_dirs = #argvs > 0
for _, argv in ipairs(argvs) do
  if not argv:find("!**/node_modules/ ", 1, true) then pruned_dirs = false end
end
t.eq("every search prunes the folder itself", pruned_dirs, true)

git.run = function()
  return {
    ok = true,
    code = 0,
    stdout = "",
    stderr = "warning: could not open directory 'node_modules/x/': Permission denied\n",
  }
end
t.eq(
  "git: a pruned folder it cannot open is no blind spot",
  select(2, scan.git_listing(t.path("shut"), 1000)),
  false
)
git.run = real_run

-- ── `d` ───────────────────────────────────────────────────────────────────────
trash.setup({ enabled = true, confirm = true }, t.adapter)

---`d` on `name/doc.md`; waits for the closing line.
local function delete_doc(name)
  t.said, questions = {}, {}
  t.at(name .. "/doc.md")
  trash.delete_current()
  assert(
    vim.wait(20000, function()
      return t.heard("to trash") or t.heard("Permanently deleted")
    end, 5),
    "no closing line"
  )
end
local function there(rel)
  return vim.uv.fs_lstat(t.path(rel)) ~= nil
end

project("d-plain")
delete_doc("d-plain")
t.eq("auto: the orphan goes along", there("d-plain/assets/shot.png"), false)

project("d-capped", { ["other.md"] = { "![shot](assets/shot.png)" } })
setup_refs({ scan = { max_files = 0 } })
without_rg(function()
  delete_doc("d-capped")
end)
setup_refs({ scan = { max_files = 5000 } })
t.eq("auto, search cut short: the document goes", there("d-capped/doc.md"), false)
t.eq("... the asset stays", there("d-capped/assets/shot.png"), true)
t.eq("... and is named with the reason", t.heard("could not look everywhere"), true)
t.eq("... the question announces no asset", questions[1]:find("asset", 1, true), nil)

---Another file takes the place of `rel`.
local function swap(rel)
  t.put(rel .. ".new", { "a different picture" })
  assert(vim.uv.fs_rename(t.path(rel), t.path(rel .. ".old")))
  assert(vim.uv.fs_rename(t.path(rel .. ".new"), t.path(rel)))
end

project("d-asked")
when_asked = function()
  swap("d-asked/assets/shot.png")
end
delete_doc("d-asked")
when_asked = nil
t.eq("swapped while the question was open: left", there("d-asked/assets/shot.png"), true)
t.eq("... the document is gone", there("d-asked/doc.md"), false)
t.eq("... and it is said", t.heard("Asset left in place"), true)

project("d-late")
when_sent = function(path)
  if path:find("d-late/doc.md", 1, true) then
    t.put("d-late/assets/shot.png", { "rewritten after the document went" })
  end
end
delete_doc("d-late")
when_sent = nil
t.eq(
  "rewritten between the two deletes: left",
  t.cat("d-late/assets/shot.png"),
  "rewritten after the document went"
)

-- a drive without a Recycle Bin: the asset comes back, and only a yes deletes it for good. What
-- was rewritten while the trash program had it is not what was checked, whatever the answer.
local guard = package.loaded["filetree.features.fileops.trash.guard"]
local plain_send = guard.send
guard.send = function(paths, cb)
  if not paths[1]:find("d-nobin/assets", 1, true) then return plain_send(paths, cb) end
  t.put("d-nobin/assets/shot.png", { "rewritten while the trash program had it" })
  cb({ { ok = false, err = "there is no trash for it", no_trash = "put back" } })
end
local asked_for_good = 0
package.loaded["filetree.util.confirm_typed"] = function(_, _, cb)
  asked_for_good = asked_for_good + 1
  cb(true)
end
local real_uis = vim.api.nvim_list_uis
vim.api.nvim_list_uis = function()
  return { {} }
end
-- the trash feature captured `confirm_typed` when it was loaded
package.loaded["filetree.features.fileops.trash"] = nil
trash = require("filetree.features.fileops.trash")
trash.setup({ enabled = true, confirm = true }, t.adapter)
project("d-nobin")
delete_doc("d-nobin")
t.eq("no trash there: asked", asked_for_good, 1)
t.eq(
  "... a yes does not delete what changed",
  t.cat("d-nobin/assets/shot.png"),
  "rewritten while the trash program had it"
)
vim.api.nvim_list_uis = real_uis
guard.send = plain_send

trash.setup({ enabled = true, confirm = true, mode = "permanent" }, t.adapter)
project("p-plain")
delete_doc("p-plain")
t.eq("for good: the orphan goes along", there("p-plain/assets/shot.png"), false)
project("p-asked")
when_asked = function()
  swap("p-asked/assets/shot.png")
end
delete_doc("p-asked")
when_asked = nil
t.eq("for good, swapped meanwhile: left", there("p-asked/assets/shot.png"), true)

t.finish("refs_assets_safety_spec")
