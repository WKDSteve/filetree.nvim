---@module 'filetree.refs.mentions'
--- The second look of the cascade delete: which files so much as name an asset?
---
--- The reference providers know a few syntaxes in a few file types. An HTML page, a style sheet, front
--- matter, a wiki embed or a buffer not saved yet can use an asset just as well, and "no provider found
--- a link" then deletes a picture that is in use. So every text file is searched for the asset's name,
--- hidden ones included and Markdown files even where they are ignored. A name counts as harmless only
--- where it is part of a Markdown or HTML link that leads to another file.

local file_id = require("filetree.util.file_id")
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

-- LaTeX sources: there an asset's name counts without its extension too.
local TEX = { tex = true, ltx = true, sty = true, cls = true }

---@class FiletreeRefsNamedAsset
---@field path string
---@field real string?
---@field name string  the basename, lowered
---@field needles string[]  the ways a link writes `name`
---@field pieces FiletreeRefsPiece[]?  a line with none of these is not looked at (see `pieces_of`)
---@field folded string?  `name` folded (see `fold`), if it is not ASCII
---@field stem string?  `name` without its extension
---@field folded_stem string?
---@field linked table<string, boolean>
---@field named table<string, boolean>

---@class FiletreeRefsPiece
---@field rx string  the pattern ripgrep looks for
---@field has fun(low: string): boolean  the same for a lowered line

---@class FiletreeRefsLineForm
---@field text string
---@field raw boolean?  the line as it stands, only lowered
---@field folded boolean?
---@field from (fun(column: integer): integer)?  the column in the line a column of `text` starts at
---@field to (fun(column: integer): integer)?  and ends at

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

-- ── Spellings ─────────────────────────────────────────────────────────────────

local ENTITIES = { amp = "&", quot = '"', apos = "'", lt = "<", gt = ">" }

-- and the letters of Latin-1, code 192 (`Agrave`) to 255 (`yuml`), in that order
do
  local code = 192
  for name in
    ([[Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc
    Iuml ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN
    szlig agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc
    iuml eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn
    yuml]]):gmatch("%a+")
  do
    ENTITIES[name] = string.char(195, code - 64)
    code = code + 1
  end
end

---The character the entity `&<body>;` stands for.
---@param body string
---@return string?
local function entity(body)
  local hex = body:match("^#[xX](%x+)$")
  local code = hex and tonumber(hex, 16) or tonumber(body:match("^#(%d+)$"))
  if not code then return ENTITIES[body] end
  if code == 0 or code > 0x10FFFF then return nil end
  return vim.fn.nr2char(code, true)
end

---The character the JSON or JavaScript escape at `s:sub(i)` stands for (`\u00fc`, two of them for a
---surrogate pair), and the last column of it.
---@param s string
---@param i integer  the column of its backslash
---@return string?
---@return integer?
local function escape_at(s, i)
  local hex = s:match("^u(%x%x%x%x)", i + 1)
  local code = hex and tonumber(hex, 16)
  if not code or code == 0 then return nil end
  local last = i + 5
  if code >= 0xD800 and code <= 0xDFFF then
    local low = code < 0xDC00 and s:match("^\\u([dD][c-fC-F]%x%x)", last + 1)
    if not low then return nil end
    code = 0x10000 + (code - 0xD800) * 0x400 + tonumber(low, 16) - 0xDC00
    last = last + 6
  end
  return vim.fn.nr2char(code, true), last
end

---`s` with the other ways to write a character undone: `%C3%BC`, `foo\_bar`, `a&amp;b`, `gr\u00fcn`.
---`from` and `to` give for a column of the result the first and the last column of `s` it stands for.
---Only the places that change are noted, so a line of megabytes costs no more than a short one.
---@param s string
---@return string plain
---@return fun(column: integer): integer from
---@return fun(column: integer): integer to
function M.plain(s)
  local out, marks = {}, {}
  local done, length = 1, 0 -- the next column of `s` to copy, and the bytes written so far
  local i = s:find("[%%\\&]")
  while i do
    local char, text, last = s:sub(i, i), nil, i
    if char == "%" then
      local hex = s:match("^%x%x", i + 1)
      local byte = hex and tonumber(hex, 16)
      if byte and byte > 0 then
        text, last = string.char(byte), i + 2
      end
    elseif char == "\\" then
      text = s:match("^%p", i + 1)
      if text then
        last = i + 1
      else
        local escaped_char, upto = escape_at(s, i)
        if escaped_char then
          text, last = escaped_char, upto --[[@as integer]]
        end
      end
    else
      local body, semicolon = s:match("^(#?%w+)();", i + 1)
      text = body and entity(body)
      if text then last = semicolon end
    end
    if text then
      local before = s:sub(done, i - 1)
      out[#out + 1], out[#out + 2] = before, text
      length = length + #before
      marks[#marks + 1] = { at = length + 1, upto = length + #text, from = i, to = last }
      length = length + #text
      done = last + 1
    end
    i = s:find("[%%\\&]", last + 1)
  end
  out[#out + 1] = s:sub(done)

  ---@param column integer
  ---@param key "from"|"to"
  local function source(column, key)
    -- the last replacement that starts at or before `column`
    local low, high = 1, #marks
    while low <= high do
      local mid = math.floor((low + high) / 2)
      if marks[mid].at <= column then
        low = mid + 1
      else
        high = mid - 1
      end
    end
    local mark = marks[high]
    if not mark then return column end
    if column <= mark.upto then return mark[key] end
    return mark.to + column - mark.upto
  end

  return table.concat(out),
    function(column)
      return source(column, "from")
    end,
    function(column)
      return source(column, "to")
    end
end

---`s` with each character that is not ASCII, its combining marks with it, as one placeholder byte,
---so that a name matches in both Unicode forms (`ü`, and `u` followed by U+0308).
---`from` and `to` are the columns as for `M.plain`, carried over from those of `s`.
---@param s string
---@param from (fun(column: integer): integer)?
---@param to (fun(column: integer): integer)?
---@return string folded
---@return fun(column: integer): integer from
---@return fun(column: integer): integer to
local function fold(s, from, to)
  local out, first, last = {}, {}, {}
  local at = 1
  for i, char in ipairs(vim.fn.split(s, [[\zs]])) do
    local stop = at + #char - 1
    out[i] = char:find("[\128-\255]") and "\1" or char
    first[i], last[i] = at, stop
    at = stop + 1
  end
  return table.concat(out),
    function(column)
      return from and from(first[column]) or first[column]
    end,
    function(column)
      return to and to(last[column]) or last[column]
    end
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

-- ── What a file has to hold ───────────────────────────────────────────────────

---`s` as ripgrep's pattern syntax reads it literally.
---@param s string
---@return string
local function escaped(s)
  return (s:gsub("[\\%.%+%*%?%(%)|%[%]{}%^%$#&%-~]", "\\%0"))
end

---Whether what stands at `text:sub(s, e)` is an argument in braces, or ends one: `{figures/shot}`.
---@param text string
---@param s integer
---@param e integer
---@return boolean
local function in_braces(text, s, e)
  return text:sub(math.max(1, s - 20), s - 1):match("[{/,]%s*$") ~= nil
    and text:match("^%s*[},]", e + 1) ~= nil
end

---@param s string
---@return FiletreeRefsPiece
local function literal(s)
  return {
    rx = escaped(s),
    has = function(low)
      return low:find(s, 1, true) ~= nil
    end,
  }
end

---The `parts` in this order, `gaps[i]` bytes at most between part `i` and the next. With `braces`,
---all of it is an argument in braces, `braces[1]` bytes at most before it and `braces[2]` after.
---@param parts string[]
---@param gaps integer[]
---@param braces integer[]?
---@return FiletreeRefsPiece
local function chain(parts, gaps, braces)
  local rx = { escaped(parts[1]) }
  for i = 2, #parts do
    rx[#rx + 1] = ("(?-u:.){0,%d}"):format(gaps[i - 1]) .. escaped(parts[i])
  end
  if braces then
    local filler = "(?-u:[^{}/,]){0,%d}"
    table.insert(rx, 1, "[{/,]\\s*" .. filler:format(braces[1]))
    rx[#rx + 1] = filler:format(braces[2]) .. "\\s*[},]"
  end

  -- `opened` and `closed` are asked only where there are braces
  local room = braces or { 0, 0 }
  -- read backwards from the name: a pattern anchored at the end would be tried from every column
  local function opened(low, s)
    local head = low:sub(math.max(1, s - room[1] - 20), s - 1):reverse()
    local inside = head:match("^([^{}/,]*)[{/,]")
    return inside ~= nil and #(inside:match("^(.-)%s*$")) <= room[1]
  end
  local function closed(low, e)
    local inside = low:sub(e + 1, e + room[2] + 20):match("^([^{}/,]*)[},]")
    return inside ~= nil and #(inside:match("^(.-)%s*$")) <= room[2]
  end

  ---Part by part, every place a match so far can end, each once: trying one choice after the other
  ---costs a factor per part for a name like `a_a_a.png` on a long line of letters.
  ---@param low string
  local function has(low)
    -- the cheap answer for almost every line
    for i = #parts, 1, -1 do
      if not low:find(parts[i], 1, true) then return false end
    end
    local ends = {} -- ascending
    local s, e = low:find(parts[1], 1, true)
    while s do
      if not braces or opened(low, s) then ends[#ends + 1] = e end
      s, e = low:find(parts[1], s + 1, true)
    end
    for i = 2, #parts do
      local reach, last = {}, 0
      for _, at in ipairs(ends) do
        -- only as far as the part may start, not to the end of a long line; and past what is known
        local window = low:sub(at + 1, at + gaps[i - 1] + #parts[i])
        s, e = window:find(parts[i], math.max(1, last - at - #parts[i] + 2), true)
        while s do
          if at + e > last then
            last = at + e
            reach[#reach + 1] = last
          end
          s, e = window:find(parts[i], s + 1, true)
        end
      end
      ends = reach
    end
    if not braces then return ends[1] ~= nil end
    for _, at in ipairs(ends) do
      if closed(low, at) then return true end
    end
    return false
  end

  return { rx = table.concat(rx), has = has }
end

---`name` with a Markdown backslash before any of its signs: `my\-shot\.png`.
---@param name string
---@return FiletreeRefsPiece
local function backslashed(name)
  return {
    rx = (name:gsub(".", function(char)
      return char:match("%p") and "\\\\?" .. escaped(char) or char
    end)),
    has = function(low)
      return low:find("\\", 1, true) ~= nil and low:gsub("\\(%p)", "%1"):find(name, 1, true) ~= nil
    end,
  }
end

---How many bytes the characters of a folded piece of a name take at most, however they are spelled
---(`%E3%81%8B%E3%82%99` for one that is not ASCII, `&#x0028;` for one that is).
---@param folded string
---@return integer
local function room(folded)
  local _, foreign = folded:gsub("\1", "")
  return 18 * foreign + 8 * (#folded - foreign)
end

---The runs of ASCII letters and digits of a folded name, which no spelling changes, and how far apart
---one may put them. Folded, the letter a combining mark belongs to is no part of a run: the other
---Unicode form lacks it.
---@param folded string
---@return string[] parts
---@return integer[] gaps
---@return integer lead  the room before the first run
---@return integer rest  and behind the last
local function runs_of(folded)
  local parts, gaps, lead, last = {}, {}, 0, 1
  for s, run, e in folded:gmatch("()(%w+)()") do
    if parts[1] then
      gaps[#parts] = room(folded:sub(last, s - 1))
    else
      lead = room(folded:sub(1, s - 1))
    end
    parts[#parts + 1] = run
    last = e
  end
  return parts, gaps, lead, room(folded:sub(last))
end

---A name with no letter or digit before its extension, not ASCII: what stands before `.ext` is the
---end of one of the spellings of such a character.
---@param ext string
---@return FiletreeRefsPiece
local function after_foreign(ext)
  local tail = "." .. ext
  -- any high byte, so a page that is not UTF-8 counts too
  local spelled = "(?-u:[\\x80-\\xFF])|%[0-9a-f]{2}|&#x?[0-9a-f]+;|&[a-z]+;|\\\\u[0-9a-f]{4}"
  return {
    rx = "(?:" .. spelled .. ")\\\\?" .. escaped(tail),
    has = function(low)
      local s = low:find(tail, 1, true)
      while s do
        local before = low:sub(math.max(1, s - 10), s - 1):gsub("\\$", "")
        if
          before:find("[\128-\255]$")
          or before:find("%%%x%x$")
          or before:find("&#x?%x+;$")
          or before:find("&%a+;$")
          or before:find("\\u%x%x%x%x$")
        then
          return true
        end
        s = low:find(tail, s + 1, true)
      end
      return false
    end,
  }
end

---What a line has to hold to be looked at for `asset`: its name as a link writes it, where another
---spelling may change the name the pieces none does, and the name without its extension in braces.
---@param asset FiletreeRefsNamedAsset
---@return FiletreeRefsPiece[]
local function pieces_of(asset)
  local out = {}
  for _, needle in ipairs(asset.needles) do
    out[#out + 1] = literal(needle)
  end
  if asset.name:find("%p") then out[#out + 1] = backslashed(asset.name) end
  local folded = fold(asset.name)
  local folded_stem, ext = folded:match("^(.+)%.([^.]*)$")
  if not (ext and ext:match("^%w+$")) then
    folded_stem, ext = nil, nil
  end
  if not asset.name:match("^[%w%.%-]+$") then
    local parts, gaps, _, rest = runs_of(folded_stem or folded)
    if parts[1] then
      if ext then
        gaps[#parts] = rest + 1 -- and a backslash before the dot
        parts[#parts + 1] = "." .. ext
      end
      out[#out + 1] = chain(parts, gaps)
    elseif ext then
      -- nothing in the stem is certain to be spelled as it is, unless it ends in a sign
      out[#out + 1] = folded_stem:sub(-1) == "\1" and after_foreign(ext) or literal("." .. ext)
    end
  end

  if not asset.stem then return out end
  if asset.stem:match("^[%w%.%-]+$") then
    out[#out + 1] = chain({ asset.stem }, {}, { 0, 0 })
    return out
  end
  local parts, gaps, lead, rest = runs_of(folded:match("^(.+)%.[^.]*$") or folded)
  out[#out + 1] = parts[1] and chain(parts, gaps, { lead, rest }) or literal("includegraphics")
  return out
end

---@param low string  a lowered line
---@param pieces FiletreeRefsPiece[]
---@return boolean
local function has_one(low, pieces)
  for _, piece in ipairs(pieces) do
    if piece.has(low) then return true end
  end
  return false
end

-- ── Search ────────────────────────────────────────────────────────────────────

---One ripgrep run for the files under `root` that match any of `patterns`.
---@param root string
---@param patterns string[]
---@param more string[]  further arguments
---@param skip table<string, boolean>  folders to leave out
---@param timeout integer
---@param cb fun(files: string[]?, problems: string[], out_of_time: boolean?)  `files` nil: ripgrep is not
---  usable here
local function rg_pass(root, patterns, more, skip, timeout, cb)
  local cmd = {
    scan.rg_binary(),
    -- the user's own configuration must not leave files out
    "--no-config",
    "--files-with-matches",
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
    stdin = table.concat(patterns, "\n") .. "\n",
    cwd = root,
  }
  local started = scan.spawn_rg(cmd, opts, function(result)
    local problems = {}
    if result.code == 124 or (result.signal ~= nil and result.signal ~= 0) then
      problems[1] = ("the search did not finish within %d ms (refs.scan.timeout_ms)"):format(
        timeout
      )
      return cb({}, problems, true)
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

---Whether `file` holds any of `pieces`. nil when it cannot be read.
---@param file string
---@param pieces FiletreeRefsPiece[]
---@return boolean?
local function holds(file, pieces)
  local lines = M.disk_lines(file)
  if not lines then return nil end
  for _, line in ipairs(lines) do
    if has_one(lower(line), pieces) then return true end
  end
  return false
end

---The same search without ripgrep: the listing git gives (or a plain walk), plus the ignored Markdown
---files.
---@param root string
---@param pieces FiletreeRefsPiece[]
---@param cfg FiletreeRefsConfig
---@param cb fun(files: string[], problems: string[])
local function walk(root, pieces, cfg, cb)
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
      local hit = holds(file, pieces)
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

---The files under `root` that hold any of `pieces`.
---@param root string
---@param pieces FiletreeRefsPiece[]
---@param cfg FiletreeRefsConfig
---@param cb fun(files: string[], problems: string[])
local function find(root, pieces, cfg, cb)
  local respect = not (cfg.scan and cfg.scan.respect_gitignore == false)
  local timeout = (cfg.scan and (cfg.scan.rg_timeout_ms or cfg.scan.timeout_ms)) or 3000
  local passes = { { args = respect and {} or { "--no-ignore" }, skip = M.SKIP_DIRS } }
  if respect then
    local documents = { "--no-ignore", "-g", "!**/" .. AGENT_WORKTREES .. "/" }
    for _, ext in ipairs(markdown.extensions) do
      vim.list_extend(documents, { "--iglob", "*." .. ext })
    end
    passes[2] = { args = documents, skip = scan.PRUNE_DIRS }
  end

  local patterns = vim.tbl_map(function(piece)
    return piece.rx
  end, pieces)
  local files, seen, problems = {}, {}, {}
  local pending, unusable, out_of_time = #passes, false, false
  for _, pass in ipairs(passes) do
    rg_pass(root, patterns, pass.args, pass.skip, timeout, function(found, trouble, late)
      if not found then unusable = true end
      out_of_time = out_of_time or late == true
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
      -- no listing of the tree after a timeout: it is synchronous, and the answer stays "incomplete"
      if unusable and not out_of_time then return walk(root, pieces, cfg, cb) end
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
  if not real_b then return false end
  local real_a = uv.fs_realpath(a)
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
  local own = uv.fs_stat(asset.path)
  for _, root in ipairs(roots) do
    local candidates = pathutil.resolve_candidates(target, file, root)
    for _, cand in ipairs(candidates) do
      if same_file(cand, asset.path, asset.real) then return "linked" end
      local stat = uv.fs_stat(cand)
      if stat and stat.type == "file" then
        -- One file under two paths: macOS finds a composed spelling of a decomposed name. What cannot be told counts
        -- as linked: then the asset stays. A file system without numbers is excluded first: there the paths above
        -- have decided already, and "cannot be told" would keep every asset.
        if own and own.ino ~= 0 and file_id.same_file(own, stat, asset.path, cand) ~= false then
          return "linked"
        end
        exists = true
      end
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

---`judge`, also for a target that spells a character another way than a link decoder undoes.
---@param link { decoded: string }
---@param file string
---@param asset FiletreeRefsNamedAsset
---@param roots string[]
---@return "linked"|"other"|"named"
local function verdict_of(link, file, asset, roots)
  local verdict = judge(link.decoded, file, asset, roots)
  if verdict == "linked" then return verdict end
  local spelled = M.plain(link.decoded)
  if spelled == link.decoded then return verdict end
  local other = judge(spelled, file, asset, roots)
  return other ~= "named" and other or verdict
end

---Whether the link target `target` ends in the asset's name.
---@param target string
---@param asset FiletreeRefsNamedAsset
---@return boolean
local function ends_in_name(target, asset)
  -- not folded: a label counts as another file's only for the very name
  return lower(ftpath.basename(target)) == asset.name
    or lower(ftpath.basename((M.plain(target)))) == asset.name
end

---The forms of `line` a name is looked for in: as it stands, with its spellings undone, and for a
---name that is not ASCII both of these folded.
---@param line string
---@param low string  `line` lowered
---@param folded boolean
---@return FiletreeRefsLineForm[]
local function forms_of(line, low, folded)
  local out = { { text = low, raw = true } }
  if line:find("[%%&\\]") then
    local text, from, to = M.plain(line)
    if text ~= line then out[2] = { text = lower(text), from = from, to = to } end
  end
  if folded and line:find("[\128-\255%%&\\]") then
    for i = 1, #out do
      local text, from, to = fold(out[i].text, out[i].from, out[i].to)
      out[#out + 1] = { text = text, from = from, to = to, folded = true }
    end
  end
  return out
end

---@param text string
---@param needle string
---@param on_hit fun(s: integer, e: integer)
local function each_hit(text, needle, on_hit)
  local s, e = text:find(needle, 1, true)
  while s do
    on_hit(s, e --[[@as integer]])
    s, e = text:find(needle, s + 1, true)
  end
end

---Note on each of `assets` what the lines of `file` say about it.
---@param lines string[]
---@param file string
---@param label string  what the message calls the file
---@param assets FiletreeRefsNamedAsset[]
---@param roots string[]
---@param cfg FiletreeRefsConfig
local function look(lines, file, label, assets, roots, cfg)
  local tex = TEX[(file:match("%.(%a+)$") or ""):lower()]
  local folded = false
  for _, asset in ipairs(assets) do
    folded = folded or asset.folded ~= nil
  end

  for _, line in ipairs(lines) do
    local low = lower(line)
    local forms, links
    for _, asset in ipairs(assets) do
      local here = has_one(low, asset.pieces)
      if here then forms = forms or forms_of(line, low, folded) end
      for _, form in ipairs(here and forms or {}) do
        local spellings, stem
        if form.folded then
          spellings, stem = { asset.folded }, asset.folded_stem
        else
          spellings, stem = form.raw and asset.needles or { asset.name }, asset.stem
        end

        for _, needle in ipairs(spellings) do
          each_hit(form.text, needle, function(s, e)
            if not whole_name(form.text, s, e) then return end
            -- where this is in the line as it stands, which is where its links are
            s, e = form.from and form.from(s) or s, form.to and form.to(e) or e
            links = links or links_of(line, cfg)
            local verdict = "named"
            for _, link in ipairs(links) do
              if s >= link.s and e <= link.e then
                verdict = verdict_of(link, file, asset, roots)
                break
              end
              -- the label of a link to another file of this name: `![shot.png](other/shot.png)`
              if
                link.label_s
                and s >= link.label_s
                and e <= link.label_e
                and ends_in_name(link.decoded, asset)
              then
                verdict = verdict_of(link, file, asset, roots)
                break
              end
            end
            if verdict == "linked" then asset.linked[label] = true end
            if verdict == "named" then asset.named[label] = true end
          end)
        end

        -- LaTeX leaves the extension out: `\includegraphics{figures/shot}`, in Markdown too
        if stem and (tex or low:find("\\includegraphics", 1, true)) then
          each_hit(form.text, stem, function(s, e)
            if in_braces(form.text, s, e) then asset.named[label] = true end
          end)
        end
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
  local list, pieces, seen = {}, {}, {}
  for _, path in ipairs(assets) do
    local name = lower(ftpath.basename(path))
    local stem = name:match("^(.+)%.[^.]*$")
    ---@type FiletreeRefsNamedAsset
    local asset = {
      path = path,
      real = uv.fs_realpath(path),
      name = name,
      needles = needles_of(path),
      folded = name:find("[\128-\255]") and fold(name) or nil,
      stem = stem,
      folded_stem = stem and stem:find("[\128-\255]") and fold(stem) or nil,
      linked = {},
      named = {},
    }
    asset.pieces = pieces_of(asset)
    list[#list + 1] = asset
    for _, piece in ipairs(asset.pieces) do
      if not seen[piece.rx] then
        seen[piece.rx] = true
        pieces[#pieces + 1] = piece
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
    local others = {}
    for _, asset in ipairs(list) do
      -- an SVG names itself
      if not same_file(file, asset.path, asset.real) then others[#others + 1] = asset end
    end
    look(lines, file, label, others, roots, opts.cfg)
  end

  find(opts.root, pieces, opts.cfg, function(files, problems)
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
