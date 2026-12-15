--- Open files as VS Code-style editor tabs.
---
--- VS Code's tabs are buffers, not Neovim tab pages: there is one layout with
--- one sidebar, and the tab bar lists the open files. This module draws the
--- listed file buffers in 'tabline' and lets you switch and close them without
--- disturbing the layout, so a file tree (`<leader>e`) or outline (`gO`) stays
--- where it is. Real tab pages still work; the tab bar then also shows which
--- one you are on.

local M = {}

--- Whether `win` shows a file rather than a sidebar, list or float.
--- @param win integer
--- @return boolean
local function is_editor_win(win)
  if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_config(win).relative ~= '' then
    return false
  end
  local buf = vim.api.nvim_win_get_buf(win)
  return vim.bo[buf].buftype == '' and vim.bo[buf].filetype ~= 'netrw'
end

--- The window files open in: the current window if it is an editor window,
--- else the most recently used one in this tab page. Nil when the tab page
--- has none.
--- @return integer?
function M.editor_win()
  local cur = vim.api.nvim_get_current_win()
  if is_editor_win(cur) then
    return cur
  end
  local prev = vim.fn.win_getid(vim.fn.winnr('#'))
  if prev ~= 0 and is_editor_win(prev) then
    return prev
  end
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if is_editor_win(win) then
      return win
    end
  end
end

--- Move focus out of a sidebar into the editor window, so what opens next
--- replaces a file and not the sidebar.
function M.focus_editor()
  local win = M.editor_win()
  if win then
    vim.api.nvim_set_current_win(win)
  end
end

--- Open file buffers in tab-bar order. An unnamed buffer only counts while it
--- has changes or is shown in the editor window, so the empty buffer Neovim
--- starts with disappears once you open a file.
--- @return integer[]
function M.list()
  local win = M.editor_win()
  local shown = win and vim.api.nvim_win_get_buf(win)
  local out = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local bo = vim.bo[buf]
    if bo.buflisted and bo.buftype == '' and bo.filetype ~= 'netrw' then
      if vim.api.nvim_buf_get_name(buf) ~= '' or bo.modified or buf == shown then
        out[#out + 1] = buf
      end
    end
  end
  return out
end

--- Tab labels: the file name, with as many parent directories as it takes to
--- tell files with the same name apart.
--- @param bufs integer[]
--- @return table<integer, string>
local function labels(bufs)
  local parts = {}
  for _, buf in ipairs(bufs) do
    local name = vim.api.nvim_buf_get_name(buf)
    parts[buf] = name == '' and {} or vim.split(vim.fn.fnamemodify(name, ':~:.'), '/', { plain = true })
  end
  local depth = {}
  for _, buf in ipairs(bufs) do
    depth[buf] = 1
  end
  local function label(buf)
    local p = parts[buf]
    if #p == 0 then
      return '[No Name]'
    end
    return table.concat(p, '/', math.max(1, #p - depth[buf] + 1))
  end
  for _ = 1, 20 do
    local seen = {}
    for _, buf in ipairs(bufs) do
      local l = label(buf)
      seen[l] = seen[l] or {}
      table.insert(seen[l], buf)
    end
    local grew = false
    for _, group in pairs(seen) do
      if #group > 1 then
        for _, buf in ipairs(group) do
          if depth[buf] < #parts[buf] then
            depth[buf] = depth[buf] + 1
            grew = true
          end
        end
      end
    end
    if not grew then
      break
    end
  end
  local out = {}
  for _, buf in ipairs(bufs) do
    out[buf] = label(buf)
  end
  return out
end

--- 'tabline'.
--- @return string
function M.tabline()
  local bufs = M.list()
  local names = labels(bufs)
  local win = M.editor_win()
  local current = win and vim.api.nvim_win_get_buf(win)
  local out = {}
  for _, buf in ipairs(bufs) do
    local hl = buf == current and '%#TabLineSel#' or '%#TabLine#'
    local text = ' ' .. names[buf] .. (vim.bo[buf].modified and ' ●' or '') .. ' '
    -- %N@…@ makes the label clickable; N reaches the handler as `minwid`.
    out[#out + 1] = ('%s%%%d@AaronEditorClick@%s%%X'):format(hl, buf, (text:gsub('%%', '%%%%')))
  end
  local tabs = #vim.api.nvim_list_tabpages()
  local right = tabs > 1 and ('%%=%%#TabLine# tab %d/%d '):format(vim.fn.tabpagenr(), tabs) or ''
  return table.concat(out) .. '%#TabLineFill#%<' .. right
end

--- Show `buf` in the editor window.
--- @param buf integer
function M.show(buf)
  M.focus_editor()
  vim.api.nvim_set_current_buf(buf)
end

--- Show the next (`step` 1) or previous (-1) editor, wrapping around.
--- @param step integer
function M.cycle(step)
  local bufs = M.list()
  if #bufs == 0 then
    return
  end
  local win = M.editor_win()
  local cur = win and vim.api.nvim_win_get_buf(win)
  local idx = 0
  for i, buf in ipairs(bufs) do
    if buf == cur then
      idx = i
    end
  end
  if idx == 0 then
    idx = step > 0 and 0 or 1
  end
  M.show(bufs[(idx - 1 + step) % #bufs + 1])
end

--- Close an editor without closing any window: windows showing it switch to
--- the editor next to it in the tab bar (or an empty buffer). Refuses a buffer
--- with unsaved changes.
--- @param buf? integer defaults to the editor window's buffer
function M.close(buf)
  if not buf then
    local win = M.editor_win()
    if not win then
      return
    end
    buf = vim.api.nvim_win_get_buf(win)
  end
  if vim.bo[buf].modified then
    vim.notify('Unsaved changes in ' .. vim.fn.bufname(buf), vim.log.levels.ERROR)
    return
  end
  local bufs = M.list()
  local idx = 1
  for i, b in ipairs(bufs) do
    if b == buf then
      idx = i
      table.remove(bufs, i)
      break
    end
  end
  local next = bufs[math.min(idx, #bufs)]
  if not next then
    next = vim.api.nvim_create_buf(true, false)
  end
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    vim.api.nvim_win_set_buf(win, next)
  end
  if vim.api.nvim_buf_is_valid(buf) then
    vim.cmd.bdelete(buf)
  end
end

--- Click handler for the tab labels: left click shows the editor, middle
--- click closes it.
--- @param buf integer
--- @param button string
function M.click(buf, _, button)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if button == 'm' then
    M.close(buf)
  else
    M.show(buf)
  end
end

function M.setup()
  -- A %@ click handler must be a global function name.
  _G.AaronEditorClick = function(minwid, clicks, button)
    M.click(minwid, clicks, button)
  end
  vim.o.showtabline = 2
  vim.o.tabline = "%!v:lua.require'aaron.editors'.tabline()"

  local group = vim.api.nvim_create_augroup('aaron.editors', { clear = true })
  -- Neovim's own tabline redraws miss changes outside the current window,
  -- and BufDelete fires while the buffer is still listed, hence the schedule.
  vim.api.nvim_create_autocmd({ 'WinEnter', 'BufAdd', 'BufDelete', 'BufWipeout', 'BufModifiedSet', 'BufFilePost' }, {
    group = group,
    callback = vim.schedule_wrap(function()
      vim.cmd.redrawtabline()
    end),
  })
end

return M
