-- Quick marks: a small harpoon-like per-project list of files.

---@class RailgunQuickMark
---@field path string path relative to the project root
---@field line integer
---@field col integer

local M = {}

local CHANGED_EVENT = "RailgunQuickMarksChanged"

local function db()
  return require("railgun").db
end

local function notify_changed()
  vim.api.nvim_exec_autocmds("User", { pattern = CHANGED_EVENT, modeline = false })
end

---@param file string absolute buffer name
---@return string
local function to_relative(file)
  return vim.fs.relpath(vim.uv.cwd(), file) or file
end

---@param buf integer
---@return string?
local function buf_path(buf)
  if vim.bo[buf].buftype ~= "" then
    return nil
  end
  local name = vim.api.nvim_buf_get_name(buf)
  if name == "" then
    return nil
  end
  return to_relative(name)
end

---@return RailgunQuickMark[]
function M.list()
  if not db() then
    return {}
  end
  return db():get_quick_marks()
end

---@param path string
---@return integer?
function M.index_of(path)
  for i, item in ipairs(M.list()) do
    if item.path == path then
      return i
    end
  end
end

--- Add the current file to the end of the list (no-op if already there).
function M.add()
  local path = buf_path(0)
  if not path then
    return
  end
  if M.index_of(path) then
    return
  end

  local pos = vim.api.nvim_win_get_cursor(0)
  local items = M.list()
  table.insert(items, { path = path, line = pos[1], col = pos[2] })
  db():set_quick_marks(items)
  notify_changed()
end

--- Remove the current file from the list.
function M.remove()
  local path = buf_path(0)
  local index = path and M.index_of(path)
  if not index then
    return
  end

  local items = M.list()
  table.remove(items, index)
  db():set_quick_marks(items)
  notify_changed()
end

---@param index integer
function M.select(index)
  local item = M.list()[index]
  if not item then
    return
  end

  -- Already there: don't reload the file or move the cursor.
  if buf_path(0) == item.path then
    return
  end

  local buf = vim.fn.bufadd(item.path)
  vim.bo[buf].buflisted = true
  vim.api.nvim_set_current_buf(buf)

  local line_count = vim.api.nvim_buf_line_count(0)
  local line = math.max(1, math.min(item.line or 1, line_count))
  pcall(vim.api.nvim_win_set_cursor, 0, { line, item.col or 0 })
end

--- Remember cursor position of a marked file when leaving it.
---@param buf integer
local function update_position(buf)
  local path = buf_path(buf)
  local index = path and M.index_of(path)
  if not index then
    return
  end

  local pos = vim.api.nvim_win_get_cursor(0)
  local items = M.list()
  local item = items[index]
  if item.line == pos[1] and item.col == pos[2] then
    return
  end

  item.line, item.col = pos[1], pos[2]
  db():set_quick_marks(items)
end

--
-- Menu
--

local menu = { win = nil, buf = nil, closing = false }

--- Apply the menu buffer contents (order / deletions) to the list.
local function sync_menu()
  local old = {}
  for _, item in ipairs(M.list()) do
    old[item.path] = item
  end

  local items, seen = {}, {}
  for _, line in ipairs(vim.api.nvim_buf_get_lines(menu.buf, 0, -1, false)) do
    local path = vim.trim(line)
    if path ~= "" and not seen[path] then
      seen[path] = true
      table.insert(items, old[path] or { path = path, line = 1, col = 0 })
    end
  end

  db():set_quick_marks(items)
  notify_changed()
end

local function close_menu()
  if menu.closing or not menu.win then
    return
  end
  menu.closing = true

  sync_menu()
  if vim.api.nvim_win_is_valid(menu.win) then
    vim.api.nvim_win_close(menu.win, true)
  end
  if vim.api.nvim_buf_is_valid(menu.buf) then
    vim.api.nvim_buf_delete(menu.buf, { force = true })
  end

  menu.win, menu.buf, menu.closing = nil, nil, false
end

local function open_menu()
  local lines = vim.tbl_map(function(item)
    return item.path
  end, M.list())

  local current = buf_path(0)

  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].buftype = "acwrite"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "railgun"
  vim.api.nvim_buf_set_name(buf, "railgun://quick-marks")
  vim.bo[buf].modified = false

  local width = math.min(math.max(60, math.floor(vim.o.columns * 0.5)), vim.o.columns - 4)
  local height = math.min(math.max(#lines, 8), vim.o.lines - 6)

  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.floor((vim.o.lines - height) / 2) - 1,
    col = math.floor((vim.o.columns - width) / 2),
    style = "minimal",
    border = "rounded",
    title = " Quick Marks ",
    title_pos = "center",
  })
  vim.wo[win].number = true

  menu.win, menu.buf = win, buf

  if current then
    local index = M.index_of(current)
    if index then
      vim.api.nvim_win_set_cursor(win, { index, 0 })
    end
  end

  local opts = { buffer = buf, nowait = true, silent = true }
  vim.keymap.set("n", "q", close_menu, opts)
  vim.keymap.set("n", "<Esc>", close_menu, opts)
  vim.keymap.set("n", "<CR>", function()
    local path = vim.trim(vim.api.nvim_get_current_line())
    close_menu()
    local index = M.index_of(path)
    if index then
      M.select(index)
    end
  end, opts)

  vim.api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buf,
    callback = function()
      sync_menu()
      vim.bo[buf].modified = false
    end,
  })
  vim.api.nvim_create_autocmd({ "BufLeave", "WinLeave" }, {
    buffer = buf,
    once = true,
    callback = close_menu,
  })
end

function M.toggle_menu()
  if menu.win and vim.api.nvim_win_is_valid(menu.win) then
    close_menu()
  else
    open_menu()
  end
end

--
-- Setup
--

function M.setup()
  local group = vim.api.nvim_create_augroup("RailgunQuickMark", { clear = true })

  vim.api.nvim_create_autocmd("BufLeave", {
    group = group,
    callback = function(ev)
      update_position(ev.buf)
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      update_position(vim.api.nvim_get_current_buf())
    end,
  })
end

M.CHANGED_EVENT = CHANGED_EVENT

return M
