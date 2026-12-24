---@module 'filetree.refs.mentions'
--- The second look of the cascade delete: which files so much as name an asset?
---
--- The reference providers know a few syntaxes in a few file types. An HTML page, a style sheet, front
--- matter, a wiki embed or a buffer not saved yet can use an asset just as well, and "no provider found
--- a link" then deletes a picture that is in use. So every text file is searched for the asset's name,
--- hidden ones included and Markdown files even where they are ignored. A name counts as harmless only
--- where it is part of a Markdown or HTML link that leads to another file.

local pathutil = require("filetree.refs.pathutil")
local ftpath = require("filetree.util.path")
local scan = require("filetree.refs.scan")
local markdown = require("filetree.refs.providers.markdown")

local uv = vim.uv or vim.loop

local M = {}

-- Never looked into: version control, installed dependencies and caches. `build`, `dist`, `target` or
-- `vendor` are not here (a folder of documents may be called that); their ignore rules keep the
-- generated ones out. The second pass, over what is ignored, leaves out all of `scan.PRUNE_DIRS`: an
-- ignored folder of that name is a build's output, large enough to run the search into its timeout.
---@type table<string, boolean>
M.SKIP_DIRS = {
  [".git"] = true,
  ["node_modules"] = true,
  [".venv"] = true,
  ["venv"] = true,
  ["__pycache__"] = true,
  [".cache"] = true,
  [".next"] = true,
}

-- Also left out of the second pass: the ignored checkouts coding agents keep inside a repository.
-- Their links lead to their own files, and there can be tens of thousands of them.
local AGENT_WORKTREES = ".claude/worktrees"

-- What the walk does not open. ripgrep tells by the content.
local BINARY = {}
for ext in
  ([[png jpg jpeg gif webp bmp ico tif tiff avif heic mp3 mp4 mov avi mkv wav ogg webm pdf zip gz tgz
  bz2 xz 7z rar tar exe dll so dylib bin o a obj lib pdb class jar wasm woff woff2 ttf otf eot docx
  xlsx pptx odt]]):gmatch("%S+")
do
  BINARY[ext] = true
end

-- Files read by the walk per event-loop tick.
local CHUNK = 50

-- How many files or folders a reason names.
local MAX_NAMED = 3

---The names of `paths` for a message, the first few of them.
---@param paths string[]
---@return string
function M.name_some(paths)
  local names, seen = {}, {}
  for _, path in ipairs(paths) do
    local name = ftpath.relative(path)
    if not seen[name] then
      seen[name] = true
      if #names == MAX_NAMED then
        names[#names + 1] = "…"
        break
      end
      names[#names + 1] = name
    end
  end
  return table.concat(names, ", ")
end

---@param s string
---@return string
local function lower(s)
  if not s:find("[\128-\255]") then return s:lower() end
  local low = vim.fn.tolower(s)
  -- positions found in the lowered line are used on the line itself
  return #low == #s and low or s:lower()
end

---@param byte string
---@return string
local function percent(byte)
  return ("%%%02X"):format(byte:byte())
end

---The ways `path`'s name is written in a link, lowered.
---@param path string
---@return string[]
local function needles_of(path)
  local name = ftpath.basename(path)
  local out, seen = {}, {}
  for _, n in ipairs({
    name,
    (name:gsub("[ ()]", percent)),
    (name:gsub("[^%w%._~%-]", percent)),
  }) do
    local low = lower(n)
    if not seen[low] then
      seen[low] = true
      out[#out + 1] = low
    end
  end
  return out
end

---The lines of `file` as it is on disk (a loaded buffer is looked at apart from it). UTF-16 is read
---as such, NUL bytes are dropped. nil when it cannot be read.
---A field so the specs can swap it.
---@param file string
---@return string[]?
function M.disk_lines(file)
  local fd = io.open(file, "rb")
  if not fd then return nil end
  local data = fd:read("*a")
  fd:close()
  if not data then return nil end
  local bom = data:sub(1, 2)
  if bom == "\255\254" or bom == "\254\255" then
    local from = bom == "\255\254" and "utf-16le" or "utf-16be"
    data = vim.iconv(data:sub(3), from, "utf-8") or data
  end
  return vim.split((data:gsub("%z", "")), "\r?\n")
end

-- ── Search ────────────────────────────────────────────────────────────────────

---One ripgrep run for the files under `root` that hold any of `needles`.
---@param root string
---@param needles string[]
---@param more string[]  further arguments
---@param skip table<string, boolean>  folders to leave out
---@param timeout integer
---@param cb fun(files: string[]?, problems: string[])  `files` nil: ripgrep is not usable here
local function rg_pass(root, needles, more, skip, timeout, cb)
  local cmd = {
    scan.rg_binary(),
    -- the user's own configuration must not leave files out
    "--no-config",
    "--files-with-matches",
    "--fixed-strings",
    "--ignore-case",
    "--color=never",
    "--hidden",
  }
  vim.list_extend(cmd, more)
  for dir in pairs(skip) do
    -- the folder itself: `dir/**` would still list it, and fail on one that cannot be listed
    cmd[#cmd + 1] = "-g"
    cmd[#cmd + 1] = "!**/" .. dir .. "/"
  end
  -- through stdin: hundreds of assets would not fit a Windows command line
  vim.list_extend(cmd, { "-f", "-", "--", root })

  local opts = {
    text = true,
    timeout = timeout,
    stdin = table.concat(needles, "\n") .. "\n",
    cwd = root,
  }
  local started = scan.spawn_rg(cmd, opts, function(result)
    local problems = {}
    if result.code == 124 or (result.signal ~= nil and result.signal ~= 0) then
      problems[1] = ("the search did not finish within %d ms (refs.scan.timeout_ms)"):format(
        timeout
      )
      return cb({}, problems)
    end
    if result.code > 1 then
      local unreadable, understood = {}, false
      for line in (result.stderr or ""):gmatch("[^\r\n]+") do
        local path = line:match("^rg: (.-): .*%(os error %d+%)%s*$")
        if path then
          understood = true
          local abs = ftpath.literal(path)
          -- a dangling link holds nothing
          if not scan.is_gone(abs) then unreadable[#unreadable + 1] = abs end
        elseif not line:find("error parsing glob", 1, true) then
          return cb(nil, {}) -- a run that failed for another reason says nothing
        end
      end
      if not understood then return cb(nil, {}) end
      if #unreadable > 0 then problems[1] = "could not read " .. M.name_some(unreadable) end
    end
    local files = {}
    for line in (result.stdout or ""):gmatch("[^\r\n]+") do
      files[#files + 1] = ftpath.slashify(ftpath.literal(line))
    end
    cb(files, problems)
  end)
  if not started then cb(nil, {}) end
end

---Whether `file` holds any of `needles`. nil when it cannot be read.
---@param file string
---@param needles string[]
---@return boolean?
local function holds(file, needles)
  local lines = M.disk_lines(file)
  if not lines then return nil end
  for _, line in ipairs(lines) do
    local low = lower(line)
    for _, needle in ipairs(needles) do
      if low:find(needle, 1, true) then return true end
    end
  end
  return false
end

---The same search without ripgrep: the listing git gives (or a plain walk), plus the ignored Markdown
---files.
---@param root string
---@param needles string[]
---@param cfg FiletreeRefsConfig
---@param cb fun(files: string[], problems: string[])
local function walk(root, needles, cfg, cb)
  local problems = {}
  local tree = { prune = M.SKIP_DIRS, problems = {} }
  local respect = not (cfg.scan and cfg.scan.respect_gitignore == false)
  local timeout = (cfg.scan and cfg.scan.timeout_ms) or 3000
  local max_files = (cfg.scan and cfg.scan.max_files) or 5000

  local listed, seen = {}, {}
  local function add(file)
    local ext = file:match("%.([%w_]+)$")
    if seen[file] or (ext and BINARY[ext:lower()]) then return end
    seen[file] = true
    listed[#listed + 1] = file
  end
  for _, file in ipairs(scan.list_tree(root, timeout, respect, tree)) do
    add(file)
  end
  if respect then
    local documents = {}
    for _, ext in ipairs(markdown.extensions) do
      documents[ext] = true
    end
    local ignored = { prune = scan.PRUNE_DIRS, problems = tree.problems }
    for _, file in ipairs(scan.list_tree(root, timeout, false, ignored)) do
      local ext = file:match("%.([%w_]+)$")
      local copy = file:sub(#root + 1):find("/" .. AGENT_WORKTREES .. "/", 1, true)
      if ext and documents[ext:lower()] and not copy then add(file) end
    end
  end

  if #tree.problems > 0 then
    problems[#problems + 1] = "could not look into " .. M.name_some(tree.problems)
  end
  local total = #listed
  if total > max_files then
    total = max_files
    problems[#problems + 1] = ("the search stopped at %d files (refs.scan.max_files)"):format(
      max_files
    )
  end

  local files, unreadable = {}, {}
  local i = 0
  local function step()
    for j = i + 1, math.min(i + CHUNK, total) do
      local file = listed[j]
      local hit = holds(file, needles)
      if hit then
        files[#files + 1] = file
      elseif hit == nil and not scan.is_gone(file) then
        unreadable[#unreadable + 1] = file
      end
    end
    i = i + CHUNK
    if i < total then return vim.schedule(step) end
    if #unreadable > 0 then
      problems[#problems + 1] = "could not read " .. M.name_some(unreadable)
    end
    cb(files, problems)
  end
  vim.schedule(step)
end

---The files under `root` that hold any of `needles`.
---@param root string
---@param needles string[]
---@param cfg FiletreeRefsConfig
---@param cb fun(files: string[], problems: string[])
local function find(root, needles, cfg, cb)
  local respect = not (cfg.scan and cfg.scan.respect_gitignore == false)
  local timeout = (cfg.scan and cfg.scan.timeout_ms) or 3000
  local passes = { { args = respect and {} or { "--no-ignore" }, skip = M.SKIP_DIRS } }
  if respect then
    local documents = { "--no-ignore", "-g", "!**/" .. AGENT_WORKTREES .. "/" }
    for _, ext in ipairs(markdown.extensions) do
      vim.list_extend(documents, { "--iglob", "*." .. ext })
    end
    passes[2] = { args = documents, skip = scan.PRUNE_DIRS }
  end

  local files, seen, problems = {}, {}, {}
  local pending, unusable = #passes, false
  for _, pass in ipairs(passes) do
    rg_pass(root, needles, pass.args, pass.skip, timeout, function(found, trouble)
      if not found then unusable = true end
      for _, file in ipairs(found or {}) do
        if not seen[file] then
          seen[file] = true
          files[#files + 1] = file
        end
      end
      for _, p in ipairs(trouble) do
        if not vim.tbl_contains(problems, p) then problems[#problems + 1] = p end
      end
      pending = pending - 1
      if pending > 0 then return end
      if unusable then return walk(root, needles, cfg, cb) end
      cb(files, problems)
    end)
  end
end

-- ── Judging what was found ────────────────────────────────────────────────────

---@param a string
---@param b string
---@param real_b string?
---@return boolean
local function same_file(a, b, real_b)
  if pathutil.same(a, b) then return true end
  local real_a = real_b and uv.fs_realpath(a)
  return real_a ~= nil and pathutil.same(real_a, real_b)
end

---Where the link `target` in `file` leads: to the asset, to another file, or nowhere that can be told.
---@param target string
---@param file string
---@param asset { path: string, real: string? }
---@param roots string[]
---@return "linked"|"other"|"named"
local function judge(target, file, asset, roots)
  local exists = false
  for _, root in ipairs(roots) do
    local candidates = pathutil.resolve_candidates(target, file, root)
    for _, cand in ipairs(candidates) do
      if same_file(cand, asset.path, asset.real) then return "linked" end
      local stat = uv.fs_stat(cand)
      if stat and stat.type == "file" then exists = true end
    end
  end
  return exists and "other" or "named"
end

---The links of `line`, with the columns of their target and, for `[label](target)`, of the label.
---@param line string
---@param cfg FiletreeRefsConfig
---@return { s: integer, e: integer, decoded: string, label_s: integer?, label_e: integer? }[]
local function links_of(line, cfg)
  local out = {}
  pcall(markdown.each_link_target, line, cfg, function(col, target, decoded)
    local link = { s = col, e = col + #target - 1, decoded = decoded }
    local close = line:sub(1, col - 1):match("^.*()%]%(<?$")
    if close then
      local open = line:sub(1, close - 1):match("^.*()%[")
      if open then
        link.label_s, link.label_e = open + 1, close - 1
      end
    end
    out[#out + 1] = link
  end)
  return out
end

---Whether `line:sub(s, e)` is a name of its own and not the tail or head of a longer one.
---@param line string
---@param s integer
---@param e integer
---@return boolean
local function whole_name(line, s, e)
  if line:sub(e + 1, e + 1):match("[%w_]") then return false end
  if not line:sub(s - 1, s - 1):match("[%w_%-]") then return true end
  -- `assets%2Fshot.png`
  return s > 3 and line:sub(s - 3, s - 1):match("^%%%x%x$") ~= nil
end

---Note in `found` what the lines of `file` say about `asset`.
---@param lines string[]
---@param file string
---@param label string  what the message calls the file
---@param asset { path: string, real: string?, needles: string[], linked: table, named: table }
---@param roots string[]
---@param cfg FiletreeRefsConfig
local function look(lines, file, label, asset, roots, cfg)
  for _, line in ipairs(lines) do
    local low = lower(line)
    local links
    for _, needle in ipairs(asset.needles) do
      local s, e = low:find(needle, 1, true)
      while s do
        if whole_name(line, s, e) then
          links = links or links_of(line, cfg)
          local verdict = "named"
          for _, link in ipairs(links) do
            if s >= link.s and e <= link.e then
              verdict = judge(link.decoded, file, asset, roots)
              break
            end
            -- the label of a link to another file of this name: `![shot.png](other/shot.png)`
            if
              link.label_s
              and s >= link.label_s
              and e <= link.label_e
              and lower(ftpath.basename(link.decoded)) == asset.needles[1]
            then
              verdict = judge(link.decoded, file, asset, roots)
              break
            end
          end
          if verdict == "linked" then asset.linked[label] = true end
          if verdict == "named" then asset.named[label] = true end
        end
        s, e = low:find(needle, s + 1, true)
      end
    end
  end
end

---@param set table<string, boolean>
---@return string[]
local function sorted(set)
  local out = vim.tbl_keys(set)
  table.sort(out)
  return out
end

---Which files name the `assets`: under `opts.root` on disk, and in every buffer with unsaved changes.
---@param assets string[]  absolute paths
---@param opts { doc: string, root: string, link_root: string, cfg: FiletreeRefsConfig }  `doc`: the file
---  being deleted, not counted; `root`: where to search; `link_root`: the project a `/x` link may mean.
---@param cb fun(found: table<string, { linked: string[], named: string[] }>, blind: string?)  `linked`:
---  files with a link to the asset; `named`: files that name it in a way that cannot be followed;
---  `blind`: why the search may have missed some.
function M.search(assets, opts, cb)
  local list, needles, seen = {}, {}, {}
  for _, path in ipairs(assets) do
    local asset = {
      path = path,
      real = uv.fs_realpath(path),
      needles = needles_of(path),
      linked = {},
      named = {},
    }
    list[#list + 1] = asset
    for _, n in ipairs(asset.needles) do
      if not seen[n] then
        seen[n] = true
        needles[#needles + 1] = n
      end
    end
  end

  local doc_real = uv.fs_realpath(opts.doc)
  local roots = { opts.link_root }
  if not pathutil.same(opts.root, opts.link_root) then roots[2] = opts.root end

  ---@param lines string[]
  ---@param file string
  ---@param label string
  local function look_all(lines, file, label)
    if same_file(file, opts.doc, doc_real) then return end
    for _, asset in ipairs(list) do
      -- an SVG names itself
      if not same_file(file, asset.path, asset.real) then
        look(lines, file, label, asset, roots, opts.cfg)
      end
    end
  end

  find(opts.root, needles, opts.cfg, function(files, problems)
    local unreadable = {}
    for _, file in ipairs(files) do
      local lines = M.disk_lines(file)
      if lines then
        look_all(lines, file, file)
      elseif not scan.is_gone(file) then
        unreadable[#unreadable + 1] = file
      end
    end
    if #unreadable > 0 then
      problems[#problems + 1] = "could not read " .. M.name_some(unreadable)
    end

    -- what is typed but not saved is in no file yet
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      local bo = vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf]
      if bo and bo.modified and (bo.buftype == "" or bo.buftype == "acwrite") then
        local name = vim.api.nvim_buf_get_name(buf)
        local file = name ~= "" and name or (uv.cwd() .. "/[No Name]")
        look_all(vim.api.nvim_buf_get_lines(buf, 0, -1, false), file, file .. " (unsaved)")
      end
    end

    local found = {}
    for _, asset in ipairs(list) do
      found[asset.path] = { linked = sorted(asset.linked), named = sorted(asset.named) }
    end
    cb(found, problems[1] and table.concat(problems, "; ") or nil)
  end)
end

return M
