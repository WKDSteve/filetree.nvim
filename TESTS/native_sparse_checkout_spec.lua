-- TESTS/native_sparse_checkout_spec.lua -- `gc` checks a folder out again that a sparse checkout leaves out: after
-- a question, the rules that are there stay, names are names, nothing in the way is lost. Real git, throwaway
-- repositories.
--
--   nvim --clean --headless -u NONE -l TESTS/native_sparse_checkout_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local t = dofile(here .. "/fake_tree.lua")
local r = dofile(here .. "/sparse_repo.lua")(t)
local native = require("filetree.native")
local git = require("filetree.native.sparse.git")
local checkout = require("filetree.native.sparse.checkout")
local windows = vim.fn.has("win32") == 1

vim.api.nvim_list_uis = function()
  return { {} }
end
local asked, answer, meanwhile = {}, nil, nil
require("lib.nvim.ui.dialog").ask = function(opts)
  asked[#asked + 1] = opts
  if meanwhile then meanwhile() end
  opts.on_answer(answer)
  return "native"
end

---Press `gc` on a row and wait for the last word: a message, or the question answered with a no.
local function press(view, row)
  r.at(view, row)
  asked, t.said = {}, {}
  r.press("gc")
  r.wait(function()
    return #t.said > 0 or (#asked > 0 and answer ~= "Yes, check out")
  end)
end
local function rules(repo)
  return vim.fn.readfile(t.path(repo .. "/.git/info/sparse-checkout"))
end
local function there(...)
  return vim.tbl_map(function(rel)
    return vim.uv.fs_lstat(t.path(rel)) ~= nil
  end, { ... })
end

local FILES = {
  ["keep/x"] = "X",
  ["a/file"] = "A",
  ["a/b/one"] = "1",
  ["a/b/deep/two"] = "2",
  ["a/c/three"] = "3",
  ["top"] = "T",
}

-- ── the question ──────────────────────────────────────────────────────────────

r.repo("cone", FILES)
r.git("cone", "sparse-checkout", "set", "--cone", "keep")
r.setup()
local view = r.tree("cone", "~a/")
r.at(view, "~a/")
r.press("l")
answer = "Cancel"
press(view, "~b/")
t.eq("it is asked", #asked, 1)
t.eq(
  "... for the folder, with the number of files",
  asked[1].question:find("Check out a/b/? 2 file(s)", 1, true),
  1
)
t.eq("... with Cancel focused", asked[1].choices[asked[1].default], "Cancel")
vim.wait(100)
t.eq("no: nothing is there, the rules are as they were", { there("cone/a"), rules("cone") }, {
  { false },
  { "/*", "!/*/", "/keep/" },
})
answer = nil
press(view, "~b/")
vim.wait(100)
t.eq("dismissed: the same", there("cone/a"), { false })

local real_uis = vim.api.nvim_list_uis
vim.api.nvim_list_uis = function()
  return {}
end
answer = "Yes, check out"
press(view, "~b/")
t.eq(
  "nobody to ask: refused",
  { #asked, there("cone/a"), t.heard("nobody is there to ask") },
  { 0, { false }, true }
)
vim.api.nvim_list_uis = real_uis

-- ── cone mode ─────────────────────────────────────────────────────────────────

press(view, "~b/")
t.eq(
  "cone: the folder is there with everything below it",
  there("cone/a/b/one", "cone/a/b/deep/two"),
  { true, true }
)
t.eq("... and the files above it, as the question said", {
  there("cone/a/file"),
  asked[1].question:find("folders above it come back", 1, true) ~= nil,
}, { { true }, true })
t.eq("... and nothing else", there("cone/a/c"), { false })
t.eq(
  "... the rules from before still hold",
  { there("cone/keep/x"), vim.tbl_contains(rules("cone"), "/keep/") },
  {
    { true },
    true,
  }
)
t.eq("... it is said", t.heard("a/b/: 2 file(s) checked out"), true)
r.wait(function()
  return r.line(view, "a/") ~= nil
end)
view:expand(t.path("cone/a"))
t.eq("... the tree shows it", r.rows(view), { "a/", "  b/", "  ~c/", "  file", "keep/", "top" })

-- a folder that is there in part, and a hidden file: the folder it lies in
press(view, "a/")
t.eq("on a folder that is there in part: the rest of it", there("cone/a/c/three"), { true })
r.git("cone", "sparse-checkout", "set", "--cone", "keep")
view:refresh()
r.wait(function()
  return r.line(view, "~a/") ~= nil
end)
r.at(view, "~a/")
r.press("l")
press(view, "~file")
t.eq(
  "on a hidden file: its folder",
  { asked[1].question:find("Check out a/?", 1, true), there("cone/a/c/three") },
  {
    1,
    { true },
  }
)
press(view, "top")
t.eq(
  "on what is not hidden the key does nothing",
  { #asked, t.heard("does not apply") },
  { 0, true }
)

-- ── something in the way ──────────────────────────────────────────────────────

local MINE = {
  { "a file with the name of the folder", "a", "a" },
  { "a file above it (cone mode brings it back)", "a/file", "a/b", ignore = true },
}
for _, mode in ipairs({ "--cone", "--no-cone" }) do
  for _, case in ipairs(MINE) do
    if not (case.ignore and mode == "--no-cone") then
      r.git("cone", "sparse-checkout", "set", mode, mode == "--cone" and "keep" or "/keep/")
      -- git is told to believe its marks, or it takes a file that is there for checked out
      r.git("cone", "config", "sparse.expectFilesOutsideOfPatterns", "true")
      r.write("cone/" .. case[2], "MINE")
      local before = rules("cone")
      require("filetree.native.sparse").reset()
      view = r.tree("cone", "keep/")
      view:refresh()
      vim.wait(200)
      asked, t.said, answer = {}, {}, "Yes, check out"
      checkout.ask({ top = t.path("cone"), rel = case[3] }, true)
      r.wait(function()
        return #t.said > 0
      end)
      t.eq(
        mode .. ", " .. case[1] .. ": not asked, said",
        { #asked, t.heard(case[2] .. " is in the way") },
        { 0, true }
      )
      t.eq("... it is as it was", { t.cat("cone/" .. case[2]), rules("cone") }, { "MINE", before })
      t.eq(
        "... and git calls nothing deleted",
        r.git("cone", "status", "--porcelain"):find(" D ", 1, true),
        nil
      )
      vim.fn.delete(t.path("cone/a"), "rf")
      r.git("cone", "config", "--unset", "sparse.expectFilesOutsideOfPatterns")
    end
  end
end

-- the rules were written a moment ago: what the tree knows says `top` is in the way
r.git("cone", "sparse-checkout", "set", "--no-cone", "/keep/")
view:refresh()
r.wait(function()
  return r.line(view, "~a/") and r.line(view, "~top") ~= nil
end)
r.at(view, "~a/")
r.git("cone", "sparse-checkout", "set", "--cone", "keep")
answer = "Cancel"
local run_now = git.run
git.run = function(top, args, opts, cb)
  return run_now(top, args, opts, function(res)
    vim.defer_fn(function()
      cb(res)
    end, args[1] == "ls-files" and 200 or 0)
  end)
end
press(view, "~a/")
git.run = run_now
t.eq("rules from a moment ago count", { #asked, t.said }, { 1, {} })
answer = "Yes, check out"

-- it arrives while the question is open
r.git("cone", "sparse-checkout", "set", "--cone", "keep")
view:refresh()
r.wait(function()
  return r.line(view, "~a/") ~= nil
end)
meanwhile = function()
  meanwhile = nil
  r.write("cone/a", "MINE")
end
press(view, "~a/")
t.eq(
  "one that came while the question was open",
  { #asked, t.cat("cone/a"), t.heard("a is in the way") },
  {
    1,
    "MINE",
    true,
  }
)
vim.fn.delete(t.path("cone/a"))
-- and in the very last moment: git itself does not write over it
local real_run = git.run
git.run = function(top, args, opts, cb)
  if args[2] == "add" then r.write("cone/a/b/one", "MINE") end
  return real_run(top, args, opts, cb)
end
view:refresh()
press(view, "~a/")
t.eq(
  "one that came after the last look: git leaves it",
  { t.cat("cone/a/b/one"), t.cat("cone/a/c/three") },
  {
    "MINE",
    "3",
  }
)
git.run = real_run
native.reset()

-- ── non-cone mode ─────────────────────────────────────────────────────────────

r.repo("free", FILES)
r.git("free", "sparse-checkout", "set", "--no-cone", "/*", "!/a/", "!/a/b/")
vim.fn.writefile(
  vim.list_extend({ "# mine" }, rules("free")),
  t.path("free/.git/info/sparse-checkout")
)
r.setup()
view = r.tree("free", "~a/")
press(view, "~a/")
t.eq(
  "non-cone: the rule is added behind the ones there are",
  rules("free"),
  { "/*", "!/a/", "!/a/b/", "/a/" }
)
t.eq(
  "... the question names it",
  asked[1].question:find("Adds the rule /a/ behind", 1, true) ~= nil,
  true
)
t.eq(
  "... and the comment git removes",
  asked[1].question:find("removes the 1 comment line(s)", 1, true) ~= nil,
  true
)
t.eq(
  "... a rule for something inside still counts",
  there("free/a/file", "free/a/c/three", "free/a/b"),
  { true, true, false }
)
t.eq("... which is said", t.heard("2 file(s) checked out, 2 still left out by another rule"), true)

-- the mark "cone" with rules that are none: git refuses, and that is said
r.git("free", "config", "--worktree", "core.sparseCheckoutCone", "true")
local before = rules("free")
r.wait(function()
  return r.line(view, "~b/") ~= nil or view:expand(t.path("free/a"))
end)
view:expand(t.path("free/a"))
press(view, "~b/")
t.eq(
  "rules git calls no cone: its reason is said, nothing changes",
  { t.heard("do not use cone mode"), rules("free") },
  {
    true,
    before,
  }
)
native.reset()

-- ── names ─────────────────────────────────────────────────────────────────────

if not windows then
  local NAMES = {
    "-dash",
    "a b",
    "back\\slash",
    "br[a]c",
    "qu?",
    "st*r",
    "#hash",
    "!bang",
    '"quo',
    "tab\tx",
    "über",
  }
  -- what a name taken for a pattern would bring along
  local files =
    { ["keep/x"] = "X", ["stXr/n"] = "N", ["bra/n"] = "N", ["quX/n"] = "N", ["backslash/n"] = "N" }
  for _, name in ipairs(NAMES) do
    files[name .. "/in"] = name
  end
  files["blank /in"], files["new\nline/in"], files["line/in"] = "B", "L", "L"
  for _, mode in ipairs({ "--cone", "--no-cone" }) do
    local repo = "names" .. mode
    r.repo(repo, files)
    r.setup()
    for _, name in ipairs(NAMES) do
      r.git(repo, "sparse-checkout", "set", mode, mode == "--cone" and "keep" or "/keep/")
      view = r.tree(repo)
      view:refresh()
      r.wait(function()
        return #vim.fn.readdir(t.path(repo)) == 2 and r.line(view, "~" .. name .. "/") ~= nil
      end)
      press(view, "~" .. name .. "/")
      local got = t.ls(repo)
      table.sort(got)
      local want = { ".git", "keep", name }
      table.sort(want)
      t.eq(
        mode .. " <" .. name .. ">: this folder and no other",
        { got, t.heard("1 file(s) checked out") },
        { want, true }
      )
    end
    r.git(repo, "sparse-checkout", "set", mode, mode == "--cone" and "keep" or "/keep/")
    view:refresh()
    r.wait(function()
      return r.line(view, "~über/") ~= nil
    end)
    local kept = rules(repo)
    press(view, "~new\nline/")
    t.eq(
      mode .. ", a line break: no rule can hold it",
      { t.heard("line break"), rules(repo) },
      { true, kept }
    )
    press(view, "~blank /")
    if mode == "--cone" then
      t.eq(
        "a blank at the end in cone mode: refused",
        { t.heard("drops a blank"), rules(repo) },
        { true, kept }
      )
    else
      t.eq("a blank at the end", there(repo .. "/blank /in"), { true })
    end
    native.reset()
  end
end

-- ── a linked worktree ─────────────────────────────────────────────────────────

r.repo("main", FILES)
r.git("main", "worktree", "add", "-q", t.path("linked"), "-b", "linked")
r.git("main", "sparse-checkout", "set", "--cone", "keep")
r.git("linked", "sparse-checkout", "set", "--cone", "keep")
r.setup()
view = r.tree("linked", "~a/")
press(view, "~a/")
t.eq(
  "a linked worktree: only that one",
  { there("linked/a/file"), there("main/a") },
  { { true }, { false } }
)

native.reset()
vim.cmd.cd("/")
t.finish("native_sparse_checkout_spec")
