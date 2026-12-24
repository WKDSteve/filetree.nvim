-- TESTS/native_preview_bytes_spec.lua -- the preview of a text file with a NUL byte in it.
--
--   nvim --clean --headless -u NONE -l TESTS/native_preview_bytes_spec.lua

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local T = dofile(here .. "/native_drive.lua")({
  name = "native_preview_bytes_spec",
  setup = { native = { watch = false } },
  features = {
    file_watcher = { enabled = false },
    preview = { enabled = true, mode = "float", cursor_debounce_ms = 10 },
  },
  files = { "app.log" },
})
-- far enough down that the look at the first bytes takes the file for text, which it is
local f = assert(io.open(T.dir .. "/app.log", "wb"))
f:write(("x"):rep(600) .. "\nab\0cd\nend\n")
f:close()

T.on("app.log")
local ran, err = pcall(require("filetree.features.ui.preview").toggle)
T.eq("the preview opens", ran or err, true)
local lines = {}
for _, win in ipairs(vim.api.nvim_list_wins()) do
  if vim.api.nvim_win_get_config(win).relative ~= "" then
    lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
  end
end
T.eq(
  "... with the lines around the byte",
  { #(lines[1] or ""), lines[2], lines[3] },
  { 600, "ab?cd", "end" }
)

T.finish()
