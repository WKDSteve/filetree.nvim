-- Test code: when something here comes back nil this file must crash and name it.
---@diagnostic disable: need-check-nil, missing-fields, duplicate-set-field
-- TESTS/refs_assets_safety_spec.lua -- the cascade delete of linked assets never takes one it cannot
-- prove to be an orphan: a reference search that was cut short or could not read a file or a folder, a
-- link leading outside the assets folder, an asset that changed after it was checked. No trash program
-- runs: guard and platform are stand-ins that move into a folder `bin` of the scratch folder.
--
--   nvim --clean --headless -u NONE -l TESTS/refs_assets_safety_spec.lua

-- argv as the plugin names it, not the full path it starts: that is planted_program_spec.lua's business
package.loaded["filetree.util.start_argv"] = nil
package.preload["filetree.util.start_argv"] = function()
  return function(argv)
    return argv
  end
end

local t =
  dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/fake_tree.lua")

-- The search for users of a file climbs up to the home folder: with the scratch folder as that limit, no marker
-- or leftover file above it (a stray `.git` in the temp folder) reaches these cases.
vim.env.HOME, vim.env.USERPROFILE = t.work, t.work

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

---Gives two files of one size one time of writing. Numbers above 2^53 often read the same (neighbours on NTFS), and
---with size or time apart it then cannot be told whether they are two files; alike in both, the paths decide.
local function alike(a, b)
  for _, rel in ipairs({ a, b }) do
    assert((vim.uv or vim.loop).fs_utime(t.path(rel), 1700000000, 1700000000))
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

-- without ripgrep the walk stands in: it blocks, and knows no ignore files (what it finds more of is kept)
local HAS_RG = vim.fn.executable("rg") == 1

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

-- ── the time the searches get ─────────────────────────────────────────────────
-- A limit tuned for a rename would cut the two searches off on a large project, and every asset would be
-- kept there: they get at least `MIN_SEARCH_TIMEOUT_MS`.
do
  local assets = refs.assets
  local real_spawn = scan.spawn_rg
  local limits, delay = {}, nil ---@type integer[], integer?
  scan.spawn_rg = function(cmd, opts, on_done)
    limits[#limits + 1] = opts.timeout
    return real_spawn(cmd, opts, function(result)
      if not delay then return on_done(result) end
      vim.defer_fn(function()
        on_done(result)
      end, delay)
    end)
  end
  local function shortest()
    local out = limits[1] or 0
    for _, limit in ipairs(limits) do
      out = math.min(out, limit)
    end
    return out
  end
  project("limit")

  setup_refs({ scan = { timeout_ms = 1 } })
  t.eq(
    "a low limit: the orphan is still offered",
    offered_and_kept(classify("limit/doc.md")),
    OFFERED
  )
  t.eq("... both searches ran", #limits >= 2, true)
  t.eq("... each with the floor", shortest(), assets.MIN_SEARCH_TIMEOUT_MS)
  setup_refs({ scan = { timeout_ms = 90000 } })
  limits = {}
  classify("limit/doc.md")
  t.eq("a higher limit is kept", shortest(), 90000)

  -- only ripgrep runs beside the editor: the listing that stands in without it blocks, and keeps the
  -- configured limit
  local real_list, listed = scan.list_tree, {} ---@type function, integer[]
  scan.list_tree = function(root, timeout, ...)
    listed[#listed + 1] = timeout
    return real_list(root, timeout, ...)
  end
  setup_refs({ scan = { timeout_ms = 2500 } })
  without_rg(function()
    return classify("limit/doc.md")
  end)
  t.eq("without ripgrep the listing ran", #listed > 0, true)
  t.eq("... with the configured limit", math.max(0, unpack(listed)), 2500)
  scan.list_tree = real_list
  setup_refs({ scan = { timeout_ms = 3000 } })

  local floor, after = assets.MIN_SEARCH_TIMEOUT_MS, assets.STILL_CHECKING_MS
  assets.STILL_CHECKING_MS = 30
  delay = 300
  t.said = {}
  t.eq(
    "a slow search: the result is unchanged",
    offered_and_kept(classify("limit/doc.md")),
    OFFERED
  )
  if HAS_RG then
    t.eq("... and the wait was announced", t.heard("Still checking"), true)
  else
    print("  n/a  a slow search is announced: no ripgrep here")
  end
  delay, assets.STILL_CHECKING_MS = nil, 60000
  t.said = {}
  classify("limit/doc.md")
  t.eq("a quick search says nothing", t.heard("Still checking"), false)

  -- running out of time still keeps everything
  assets.MIN_SEARCH_TIMEOUT_MS = 0
  scan.spawn_rg = function(_, _, on_done)
    vim.schedule(function()
      on_done({ code = 124, signal = 9, stdout = "", stderr = "" })
    end)
    return true
  end
  local out = classify("limit/doc.md")
  t.eq("a search that ran out of time: kept", offered_and_kept(out), KEPT)
  t.eq("... with the reason", out.why:find("did not finish within", 1, true) ~= nil, true)

  scan.spawn_rg = real_spawn
  assets.MIN_SEARCH_TIMEOUT_MS, assets.STILL_CHECKING_MS = floor, after
end

-- ── a referrer that cannot be read ────────────────────────────────────────────
project("locked", { ["other.md"] = { "![shot](assets/shot.png)" } })
local real_lines_of = scan.lines_of
local mentions = require("filetree.refs.mentions")
local real_disk_lines = mentions.disk_lines
scan.lines_of = function(file)
  if file:find("locked/other.md", 1, true) then return nil end
  return real_lines_of(file)
end
mentions.disk_lines = function(file)
  if file:find("locked/other.md", 1, true) then return nil end
  return real_disk_lines(file)
end
r = classify("locked/doc.md")
t.eq("an unreadable file: kept", offered_and_kept(r), KEPT)
t.eq("... the reason names it", r.why:find("other.md", 1, true) ~= nil, true)
scan.lines_of, mentions.disk_lines = real_lines_of, real_disk_lines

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

-- an assets folder that is itself a link: inside the project its files are searched for; a store
-- outside may be used by projects nobody looks at
for _, case in ipairs({
  { name = "rootlink", store = "shared-store", want = { {}, { "pic.png" } } },
  { name = "inlink", store = "inlink/store", want = { { "pic.png" }, {} } },
}) do
  t.put(case.store .. "/pic.png", { "PNG" })
  project(case.name, { ["doc.md"] = { "![a](media/pic.png)" } })
  local link = t.path(case.name .. "/media")
  if vim.uv.fs_symlink(t.path(case.store), link, { dir = true, junction = true }) then
    r = classify(case.name .. "/doc.md", { roots = { "media" } })
    t.eq("a linked assets root, " .. case.store, offered_and_kept(r), case.want)
    vim.uv.fs_unlink(link)
    if vim.uv.fs_lstat(link) then vim.uv.fs_rmdir(link) end
  else
    print("  n/a  a linked assets root: no symlinks or junctions here")
  end
end

-- ── referrers the structured search does not read ─────────────────────────────
-- A name that shows up anywhere else keeps the asset, unless it is a link to another file.
---`name/doc.md` with `more` beside it, classified with ripgrep and with the walk.
local function both(name, more, expected, label)
  project(name, more)
  if more["sub/assets/shot.png"] then
    alike(name .. "/assets/shot.png", name .. "/sub/assets/shot.png")
  end
  t.eq(label, offered_and_kept(classify(name .. "/doc.md")), expected)
  t.eq(
    label .. " (without ripgrep)",
    offered_and_kept(without_rg(function()
      return classify(name .. "/doc.md")
    end)),
    expected
  )
end
both("html", { ["page.html"] = { '<img src="assets/shot.png">' } }, KEPT, "an HTML page: kept")
both(
  "css",
  { ["web/site.css"] = { "body { background: url('../assets/shot.png') }" } },
  KEPT,
  "a style sheet: kept"
)
both(
  "front",
  { ["post.md"] = { "---", "image: assets/shot.png", "---" } },
  KEPT,
  "front matter: kept"
)
both("wiki", { ["note.md"] = { "![[shot.png]]" } }, KEPT, "a wiki embed: kept")
both("angle", { ["ref.md"] = { "[s]: <assets/shot.png>" } }, KEPT, "an angle definition: kept")
both(
  "hidden",
  { [".github/readme.md"] = { "![s](../assets/shot.png)" } },
  KEPT,
  "a hidden folder: kept"
)
both(
  "built",
  { ["docs/build/howto.md"] = { "![s](../../assets/shot.png)" } },
  KEPT,
  "a folder called build: kept"
)
both("ignored", {
  [".ignore"] = { "private/" },
  ["private/diary.md"] = { "![s](../assets/shot.png)" },
}, KEPT, "an ignored document: kept")
both("own", {
  ["sub/assets/shot.png"] = { "PN2" },
  ["sub/b.md"] = { "![shot.png](assets/shot.png)", '<img src="assets/shot.png">' },
}, OFFERED, "a link to another file of that name: offered")
both("longer", {
  ["o.md"] = { "screenshot.png my-shot.png shot.pngx" },
}, OFFERED, "a longer name: offered")
both("modules", {
  ["node_modules/pkg/readme.md"] = { "![s](../../assets/shot.png)" },
}, OFFERED, "an installed package: not looked into")

if HAS_RG then
  project("outputs", {
    [".ignore"] = { "target/" },
    ["target/doc/readme.md"] = { "![s](../../assets/shot.png)" },
  })
  t.eq(
    "an ignored build output: not looked into",
    offered_and_kept(classify("outputs/doc.md")),
    OFFERED
  )

  project("agents", {
    [".ignore"] = { ".claude/" },
    [".claude/worktrees/x/note.md"] = { "![s](assets/shot.png)" },
  })
  t.eq("an agent's checkout: not looked into", offered_and_kept(classify("agents/doc.md")), OFFERED)
else
  print("  n/a  ignored build outputs and checkouts are not looked into: no ripgrep here")
end

-- what the message has to say: the file, and why
project("said", { ["page.html"] = { '<img src="assets/shot.png">' } })
t.said = {}
classify("said/doc.md")
t.eq("a mention names the file", t.heard("page.html"), true)
t.eq("... and the asset", t.heard("shot.png"), true)
project("said2", { ["docs/other.md"] = { "![s](../assets/shot.png)" } })
t.said = {}
classify("said2/doc.md")
t.eq("a referrer is named", t.heard("other.md"), true)
project("said3", { ["sub/x.md"] = { "-" } })
t.said = {}
rg_meets_a_shut_folder("", function()
  return classify("said3/doc.md")
end)
t.said = {}
project("shut2")
do
  vim.system = function(argv, opts, on_exit)
    if argv[1] ~= scan.rg_binary() then return real_system(argv, opts, on_exit) end
    on_exit({
      code = 2,
      signal = 0,
      stdout = "",
      stderr = "rg: " .. t.path("shut2/locked-folder") .. ": Access is denied. (os error 5)\n",
    })
    return { kill = function() end }
  end
  local real_stat_ = vim.uv.fs_stat
  vim.uv.fs_stat = function(path)
    if path:find("locked-folder", 1, true) then return { type = "directory" } end
    return real_stat_(path)
  end
  classify("shut2/doc.md")
  vim.uv.fs_stat, vim.system = real_stat_, real_system
end
t.eq("an unreadable folder is named", t.heard("locked-folder"), true)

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

-- ── an unsaved buffer ─────────────────────────────────────────────────────────
project("unsaved", { ["other.md"] = { "nothing yet" } })
local buf = vim.fn.bufadd(t.path("unsaved/other.md"))
vim.fn.bufload(buf)
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "![s](assets/shot.png)" })
t.eq("a link not saved yet: kept", offered_and_kept(classify("unsaved/doc.md")), KEPT)
vim.api.nvim_buf_delete(buf, { force = true })
buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "![s](assets/shot.png)" })
t.eq("... in a buffer without a name", offered_and_kept(classify("unsaved/doc.md")), KEPT)
vim.api.nvim_buf_delete(buf, { force = true })
t.eq("... and offered once it is gone", offered_and_kept(classify("unsaved/doc.md")), OFFERED)

project("removed", { ["other.md"] = { "![s](assets/shot.png)" } })
buf = vim.fn.bufadd(t.path("removed/other.md"))
vim.fn.bufload(buf)
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "the link is gone, not saved yet" })
t.eq(
  "a link removed but not saved: still on disk, kept",
  offered_and_kept(classify("removed/doc.md")),
  KEPT
)
vim.api.nvim_buf_delete(buf, { force = true })

-- ── the repository around a nested project ────────────────────────────────────
t.put("mono/.git/HEAD", { "ref: refs/heads/main" })
project("mono/pkg")
t.put("mono/README.md", { "![s](pkg/assets/shot.png)" })
t.eq(
  "a referrer outside the nested project: kept",
  offered_and_kept(classify("mono/pkg/doc.md")),
  KEPT
)
t.put("super/.git/HEAD", { "ref: refs/heads/main" })
project("super/sub")
t.put("super/sub/.git", { "gitdir: ../.git/modules/sub" })
t.put("super/README.md", { "![s](sub/assets/shot.png)" })
t.eq("... around a submodule too", offered_and_kept(classify("super/sub/doc.md")), KEPT)

-- ── a document reached through a link ─────────────────────────────────────────
-- no project marker of its own: the project is the one the link stands in
t.put("vault/assets/shot.png", { "PNG" })
t.put("vault/doc.md", { "![shot](assets/shot.png)" })
t.put("vault/other.md", { "![shot](assets/shot.png)" })
t.put("via/.luarc.json", { "{}" })
if vim.uv.fs_symlink(t.path("vault"), t.path("via/link"), { dir = true, junction = true }) then
  t.eq(
    "a document behind a linked folder: what lies out there is kept",
    offered_and_kept(classify("via/link/doc.md")),
    KEPT
  )
  vim.uv.fs_unlink(t.path("via/link"))
  if vim.uv.fs_lstat(t.path("via/link")) then vim.uv.fs_rmdir(t.path("via/link")) end
else
  print("  n/a  a document behind a linked folder: no symlinks or junctions here")
end

local symlink = require("filetree.util.symlink")
local real_is_link = symlink.is_link
symlink.is_link = function(path)
  return path:find("alias/doc.md", 1, true) ~= nil or real_is_link(path)
end
project("alias")
r = classify("alias/doc.md")
t.eq("a link to a document takes nothing along", { r.offered, r.kept }, { {}, {} })
symlink.is_link = real_is_link

-- ── other spellings of a name ───────────────────────────────────────────────
---`dir/doc.md` linking `assets/<name>`, and `line` in `referrer`: classified with and without ripgrep.
local function spelled(dir, name, referrer, line, label, offered)
  t.put(dir .. "/.luarc.json", { "{}" })
  t.put(dir .. "/assets/" .. name, { "PNG" })
  t.put(dir .. "/doc.md", { "![a](<assets/" .. name .. ">)" })
  t.put(dir .. "/" .. referrer, { line })
  local want = offered and { { name }, {} } or { {}, { name } }
  t.eq(label, offered_and_kept(classify(dir .. "/doc.md")), want)
  t.eq(
    label .. " (without ripgrep)",
    offered_and_kept(without_rg(function()
      return classify(dir .. "/doc.md")
    end)),
    want
  )
end
spelled("e-amp", "a&b.png", "page.html", '<img src="assets/a&amp;b.png">', "an entity for &: kept")
spelled(
  "e-dec",
  "it's.png",
  "page.html",
  '<img src="assets/it&#39;s.png">',
  "a decimal entity: kept"
)
spelled("e-hex", "it's.png", "page.html", '<img src="assets/it&#x27;s.png">', "a hex entity: kept")
spelled(
  "b-under",
  "foo_bar.png",
  "o.md",
  "![x](assets/foo\\_bar.png)",
  "an escaped underscore: kept"
)
spelled("b-paren", "a(1).png", "o.md", "![x](assets/a\\(1\\).png)", "escaped parentheses: kept")
spelled(
  "p-part",
  "ü(1).png",
  "o.html",
  '<img src="assets/%C3%BC(1).png">',
  "encoded in part: kept"
)
spelled(
  "p-low",
  "ü(1).png",
  "o.html",
  '<img src="assets/%c3%bc(1).png">',
  "... with small hex digits: kept"
)
spelled(
  "u-nfd-name",
  "grün.png",
  "o.html",
  '<img src="assets/grün.png">',
  "a decomposed name, composed text: kept"
)
spelled(
  "u-nfc-name",
  "grün.png",
  "o.html",
  '<img src="assets/grün.png">',
  "a composed name, decomposed text: kept"
)
spelled(
  "u-other",
  "мой.png",
  "o.html",
  '<img src="assets/мой.png">',
  "another script, decomposed text: kept"
)
spelled(
  "u-none",
  "a(1).png",
  "o.md",
  "another.png, a(2).png, ba(1).png",
  "other names: offered",
  true
)
spelled(
  "u-none2",
  "grün.png",
  "o.html",
  "a green.png and a gr.png",
  "another umlaut name: offered",
  true
)
spelled(
  "tex",
  "shot.png",
  "paper.tex",
  "\\includegraphics[width=3cm]{shot}",
  "LaTeX without the extension: kept"
)
spelled(
  "tex-path",
  "shot.png",
  "sec/a.tex",
  "\\includegraphics{../assets/shot}",
  "... with a path: kept"
)
spelled(
  "tex-umlaut",
  "grün.png",
  "paper.tex",
  "\\includegraphics{grün}",
  "... a decomposed stem: kept"
)
spelled(
  "tex-other",
  "shot.png",
  "paper.tex",
  "\\includegraphics{screenshot}",
  "... another stem: offered",
  true
)
spelled(
  "tex-md",
  "shot.png",
  "o.md",
  "a set {shot} of braces",
  "... a stem outside LaTeX: offered",
  true
)

-- a spelled link to another file of the name is that file's, a spelled link to the asset is a link
---`dir/doc.md` linking `assets/<name>`, a second `other/<name>`, and `line` in `dir/o.md`.
local function two_of(dir, name, line)
  t.put(dir .. "/.luarc.json", { "{}" })
  t.put(dir .. "/assets/" .. name, { "PNG" })
  t.put(dir .. "/other/" .. name, { "PNG" })
  t.put(dir .. "/doc.md", { "![a](<assets/" .. name .. ">)" })
  t.put(dir .. "/o.md", { line })
  alike(dir .. "/assets/" .. name, dir .. "/other/" .. name)
  return classify(dir .. "/doc.md")
end
t.eq(
  "an escaped link to another file: offered",
  offered_and_kept(two_of("o-under", "foo_bar.png", "![x](other/foo\\_bar.png)")),
  { { "foo_bar.png" }, {} }
)
t.eq(
  "an entity in a link to another file: offered",
  offered_and_kept(two_of("o-amp", "a&b.png", '<img src="other/a&amp;b.png">')),
  { { "a&b.png" }, {} }
)
t.eq(
  "a partly encoded link to another file: offered",
  offered_and_kept(two_of("o-part", "ü(1) x.png", '<img src="other/%c3%bc(1)%20x.png">')),
  { { "ü(1) x.png" }, {} }
)
-- two files whose numbers above 2^53 read as one (neighbours on NTFS): the other one is not taken for the asset.
-- Alike in size and time the paths decide (Windows), elsewhere the creation time does; with another size it cannot be
-- told, and the asset stays.
for _, size in ipairs({ "alike", "apart" }) do
  local uv = vim.uv or vim.loop
  local real = uv.fs_stat
  local windows = require("filetree.util.platform").is_windows()
  local dir = "o-ino-" .. size
  uv.fs_stat = function(path, ...)
    local s = real(path, ...)
    if type(s) == "table" and s.type == "file" and path:match("n_o%.png$") then
      local other = path:match("other[/\\]n_o%.png$") ~= nil
      s.ino = 2 ^ 60
      s.birthtime = { sec = (other and size == "alike" and not windows) and 2 or 1, nsec = 0 }
    end
    return s
  end
  t.put(dir .. "/.luarc.json", { "{}" })
  t.put(dir .. "/assets/n_o.png", { "PNG" })
  t.put(dir .. "/other/n_o.png", { size == "alike" and "PN2" or "another picture" })
  t.put(dir .. "/doc.md", { "![a](<assets/n_o.png>)" })
  t.put(dir .. "/o.md", { "![x](other/n\\_o.png)" })
  alike(dir .. "/assets/n_o.png", dir .. "/other/n_o.png")
  local found = classify(dir .. "/doc.md")
  uv.fs_stat = real
  if size == "alike" then
    t.eq(
      "another file under the same number: offered",
      offered_and_kept(found),
      { { "n_o.png" }, {} }
    )
  else
    t.eq(
      "... with another size it cannot be told: kept",
      offered_and_kept(found),
      { {}, { "n_o.png" } }
    )
  end
end
-- ... and one that agrees in size and times, too: the paths tell them apart, unless a file has a second name
for _, links in ipairs({ 1, 2 }) do
  local uv = vim.uv or vim.loop
  local real = uv.fs_stat
  local dir, at = "o-twin" .. links, { sec = 1, nsec = 0 }
  uv.fs_stat = function(path, ...)
    local s = real(path, ...)
    if type(s) == "table" and s.type == "file" and path:match("t_w%.png$") then
      s.ino, s.size, s.nlink = 2 ^ 60, 3, links
      s.mtime, s.birthtime, s.ctime = at, at, at
    end
    return s
  end
  t.put(dir .. "/.luarc.json", { "{}" })
  t.put(dir .. "/assets/t_w.png", { "PNG" })
  t.put(dir .. "/other/t_w.png", { "PNG" })
  t.put(dir .. "/doc.md", { "![a](<assets/t_w.png>)" })
  t.put(dir .. "/o.md", { "![x](other/t\\_w.png)" })
  local found = classify(dir .. "/doc.md")
  uv.fs_stat = real
  if links == 1 and require("filetree.util.platform").is_windows() then
    t.eq("a twin under the number: offered", offered_and_kept(found), { { "t_w.png" }, {} })
  else
    t.eq(
      "... with a second name it cannot be told: kept",
      offered_and_kept(found),
      { {}, { "t_w.png" } }
    )
  end
end
-- a file moved onto the place of the offered asset can agree in number, size and times but the change time
do
  local uv = vim.uv or vim.loop
  local real = uv.fs_lstat
  local moved = 0
  uv.fs_lstat = function(path, ...)
    local s = real(path, ...)
    if type(s) == "table" and path:match("c_t%.png$") then
      s.ctime = { sec = 1 + moved, nsec = 0 }
    end
    return s
  end
  t.put("o-ctime/c_t.png", { "PNG" })
  local candidate = { resolved = t.path("o-ctime/c_t.png") }
  candidate.identity = refs.assets.identity(candidate.resolved)
  t.eq("nothing happened: unchanged", (refs.assets.unchanged(candidate)), true)
  moved = 1
  t.eq("another change time: not deleted", (refs.assets.unchanged(candidate)), false)
  uv.fs_lstat = real
end
t.eq(
  "an escaped link to the asset: linked",
  two_of("l-under", "foo_bar.png", "![x](assets/foo\\_bar.png)").why,
  "referenced"
)
t.eq(
  "an entity in a link to the asset: linked",
  two_of("l-amp", "a&b.png", '<img src="assets/a&amp;b.png">').why,
  "referenced"
)

-- macOS finds a composed spelling of a decomposed name (and the other way round): one file under two
-- spellings is told by its identity. A hard link stands in for that here.
t.put("same/.luarc.json", { "{}" })
t.put("same/assets/shot.png", { "PNG" })
t.put("same/other/keep.md", { "" })
assert((vim.uv or vim.loop).fs_link(t.path("same/assets/shot.png"), t.path("same/other/shot.png")))
t.put("same/doc.md", { "![a](assets/shot.png)" })
t.put("same/o.md", { "![x](other/shot.png)" })
t.eq("a link to the same file by another path", classify("same/doc.md").why, "referenced")

-- a label naming the asset over a link to a file that only folds to the same name
t.put("lbl/.luarc.json", { "{}" })
t.put("lbl/assets/grün.png", { "PNG" })
t.put("lbl/other/grön.png", { "PNG" })
t.put("lbl/doc.md", { "![a](assets/grün.png)" })
t.put("lbl/o.md", { "![grün.png](other/grön.png)" })
t.eq("a label over another umlaut name: kept", offered_and_kept(classify("lbl/doc.md")), {
  {},
  { "grün.png" },
})

spelled(
  "tex-spaces",
  "shot.png",
  "paper.tex",
  "\\includegraphics{ shot }",
  "LaTeX with spaces: kept"
)

spelled(
  "f-dec",
  "é.png",
  "o.html",
  '<img src="assets/&#233;.png">',
  "a name of one foreign letter as an entity: kept"
)
spelled(
  "f-pct",
  "é.png",
  "o.md",
  "![x](assets/%c3%a9\\.png)",
  "... percent-encoded before an escaped dot: kept"
)
spelled("f-none", "é.png", "o.md", "a photo.png and e.png", "... other names: offered", true)
spelled(
  "b-plain",
  "my-shot.png",
  "o.md",
  "![x](assets/my\\-shot\\.png)",
  "an escaped dot and hyphen: kept"
)
spelled(
  "f-punct",
  "(e\204\129).png",
  "o.html",
  '<img src="assets/(é).png">',
  "a foreign letter between signs, decomposed on disk: kept"
)

spelled(
  "j-umlaut",
  "grün.png",
  "data.json",
  '{ "img": "assets/gr\\u00fcn.png" }',
  "a JSON escape for a letter: kept"
)
spelled(
  "j-nfd",
  "gru\204\136n.png",
  "data.json",
  '{ "img": "assets/gr\\u00fcn.png" }',
  "... for a name decomposed on disk: kept"
)
spelled(
  "j-slash",
  "shot.png",
  "data.js",
  'const img = "assets\\u002Fshot.png"',
  "a JSON escape for the slash: kept"
)
spelled(
  "j-amp",
  "a&b.png",
  "data.json",
  '{ "img": "assets/a\\u0026b.png" }',
  "a JSON escape for &: kept"
)
spelled(
  "j-pair",
  "\240\159\152\128.png",
  "data.json",
  '{ "img": "assets/\\ud83d\\ude00.png" }',
  "a JSON surrogate pair: kept"
)
spelled(
  "n-uml",
  "grün.png",
  "page.html",
  '<img src="assets/gr&uuml;n.png">',
  "a named entity for a letter: kept"
)
spelled(
  "n-cap",
  "Ärger.png",
  "page.html",
  '<img src="assets/&Auml;rger.png">',
  "... for a capital one: kept"
)
spelled(
  "tex-in-md",
  "shot.png",
  "o.md",
  "\\includegraphics[width=3cm]{shot}",
  "includegraphics in Markdown: kept"
)
spelled(
  "b-mixed",
  "grün.png",
  "o.md",
  "![x](assets/gr%c3%bcn\\.png)",
  "percent-encoded and an escaped dot: kept"
)
spelled("u-latin1", "é.png", "o.html", '<img src="assets/\233.png?v=%E9">', "a Latin-1 page: kept")
spelled(
  "n-one",
  "é.png",
  "o.html",
  '<img src="assets/&eacute;.png">',
  "a name of one letter as a named entity: kept"
)

-- a name of repeated short runs and a long line of the same letters: the walk of the runs is linear,
-- not one step per way to choose them
do
  ---CPU time of this process so far, user and system: what else the machine does is not counted.
  ---@return number milliseconds
  local function cpu_ms()
    local used = vim.uv.getrusage()
    return (used.utime.sec + used.stime.sec) * 1000 + (used.utime.usec + used.stime.usec) / 1000
  end
  local name = "a" .. ("_a"):rep(7) .. ".png"
  t.put("runs/.luarc.json", { "{}" })
  t.put("runs/assets/" .. name, { "PNG" })
  t.put("runs/doc.md", { "![a](assets/" .. name .. ")" })
  t.put("runs/o.txt", { "see other/" .. name, ("a"):rep(120) .. " b.png" })
  local started = cpu_ms()
  local found = classify("runs/doc.md")
  local ms = cpu_ms() - started
  print(("  info  repeated runs: %.0f ms CPU"):format(ms))
  t.eq("a name of repeated runs: kept", offered_and_kept(found), { {}, { name } })
  -- with backtracking it took 17 s
  t.eq("... and without backtracking", ms < 3000 or ms, true)
end
spelled("r-enc", "a_a_b.png", "o.txt", "assets/a%5Fa%5Fb.png", "repeated runs, encoded: kept")

-- ripgrep has to take every pattern: a refused one would fall back to the walk, unseen
if vim.fn.executable("rg") == 1 then
  t.put("rx/.luarc.json", { "{}" })
  local names = { "a(1) [x] {y}+$^.png", "é.png", "grün.png", "a&b#c~d-e.png", "plain.png" }
  local links = {}
  for i, name in ipairs(names) do
    t.put("rx/assets/" .. name, { "PNG" })
    links[i] = "![a](<assets/" .. name .. ">)"
  end
  t.put("rx/doc.md", links)
  local real_list, walked = scan.list_tree, 0
  scan.list_tree = function(...)
    walked = walked + 1
    return real_list(...)
  end
  local taken = classify("rx/doc.md")
  scan.list_tree = real_list
  t.eq("ripgrep takes the patterns", { walked, taken.kept, taken.why }, { 0, {}, "" })
end

-- a short name without its extension is no reason to read every file
t.put("short/.luarc.json", { "{}" })
t.put("short/assets/a.png", { "PNG" })
t.put("short/doc.md", { "![a](assets/a.png)" })
t.put("short/prose.md", { "what a day for a walk" })
if vim.fn.executable("rg") == 1 then
  local engine = require("filetree.refs.mentions")
  local real_lines, read = engine.disk_lines, false
  engine.disk_lines = function(file)
    read = read or file:match("prose%.md$") ~= nil
    return real_lines(file)
  end
  t.eq("a short name is offered", offered_and_kept(classify("short/doc.md")), { { "a.png" }, {} })
  t.eq("... and prose is not read for it", read, false)
  engine.disk_lines = real_lines
end

t.eq(
  "entities a Windows name cannot show",
  require("filetree.refs.mentions").plain("A&quot;b&lt;c&gt;d&apos;e"),
  "A\"b<c>d'e"
)

-- the columns behind the replacements are those of the line as it stands
do
  local line = "a%20b&amp;c\\_d end"
  local plain, from, to = require("filetree.refs.mentions").plain(line)
  local columns = {}
  for _, at in ipairs({ 1, 2, 3, 4, 5, 6, 7, 9 }) do
    columns[#columns + 1] = line:sub(from(at), to(at))
  end
  t.eq("spelled characters are undone", plain, "a b&c_d end")
  t.eq("... each from its columns", columns, { "a", "%20", "b", "&amp;", "c", "\\_", "d", "e" })
end

-- git's warnings are read, so it has to say them in English
git.run = function(_, opts)
  local english = opts.env ~= nil and opts.env.LC_ALL == "C"
  return {
    ok = true,
    code = 0,
    stdout = "",
    stderr = english and "warning: could not open directory 'sub/': Permission denied\n"
      or "Warnung: Konnte Verzeichnis 'sub/' nicht öffnen: Permission denied\n",
  }
end
t.eq("git is asked in English", select(2, scan.git_listing(t.path("shut"), 1000)), true)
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
t.eq(
  "... the question announces no asset to go",
  questions[1]:find("will be deleted", 1, true),
  nil
)
t.eq(
  "... and says that one stays",
  questions[1]:find("(1 asset stays: not proven unused)", 1, true) ~= nil,
  true
)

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
