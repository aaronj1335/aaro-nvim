-- VS Code-style editor tabs: the tab bar lists open files (buffers), not tab
-- pages, so switching or closing one leaves the layout and its sidebars alone.

local M = {}

local function is_file(buf)
  return vim.bo[buf].buftype == '' and vim.bo[buf].filetype ~= 'netrw'
end

local function is_editor(win)
  return vim.api.nvim_win_get_config(win).relative == '' and is_file(vim.api.nvim_win_get_buf(win))
end

-- The window files open in: the current or previous window, else any in this
-- tab page.
local function editor_win()
  local prev = vim.fn.win_getid(vim.fn.winnr('#'))
  for _, win in ipairs({ vim.api.nvim_get_current_win(), prev, unpack(vim.api.nvim_tabpage_list_wins(0)) }) do
    if is_editor(win) then
      return win
    end
  end
end

function M.focus_editor()
  local win = editor_win()
  if win then
    vim.api.nvim_set_current_win(win)
  end
end

-- Tabs that have been moved (or restored from a session), in tab bar order.
-- The rest follow by buffer number, so a newly opened file goes at the end.
local order = {}

-- An unnamed buffer only counts while it has changes or is shown, so the empty
-- buffer Neovim starts with disappears once you open a file.
function M.list()
  local win = editor_win()
  local shown = win and vim.api.nvim_win_get_buf(win)
  local bufs = vim
    .iter(vim.api.nvim_list_bufs())
    :filter(function(buf)
      return vim.bo[buf].buflisted
        and is_file(buf)
        and (vim.api.nvim_buf_get_name(buf) ~= '' or vim.bo[buf].modified or buf == shown)
    end)
    :totable()
  local pos = {}
  for i, buf in ipairs(order) do
    pos[buf] = i
  end
  table.sort(bufs, function(a, b)
    return (pos[a] or #order + a) < (pos[b] or #order + b)
  end)
  return bufs
end

-- File names, with just enough parent directories to tell equal names apart.
local function labels(bufs)
  local parts = {}
  for _, buf in ipairs(bufs) do
    parts[buf] = vim.split(vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ':~:.'), '/', { plain = true })
  end
  local out = {}
  for _, a in ipairs(bufs) do
    local pa, depth = parts[a], 1
    for _, b in ipairs(bufs) do
      local pb, same = parts[b], 0
      while a ~= b and same < math.min(#pa, #pb) and pa[#pa - same] == pb[#pb - same] do
        same = same + 1
      end
      depth = math.max(depth, same + 1)
    end
    out[a] = pa[#pa] == '' and '[No Name]' or table.concat(pa, '/', math.max(1, #pa - depth + 1))
  end
  return out
end

function M.tabline()
  local bufs = M.list()
  local names = labels(bufs)
  local win = editor_win()
  local current = win and vim.api.nvim_win_get_buf(win)
  local out = {}
  for _, buf in ipairs(bufs) do
    local text = (' %s%s '):format(names[buf], vim.bo[buf].modified and ' ●' or '')
    -- %N@func@…%X makes the label clickable and passes N to func as `minwid`.
    out[#out + 1] = ("%s%%%d@v:lua.require'aaron.editors'.click@%s%%X"):format(
      buf == current and '%#TabLineSel#' or '%#TabLine#',
      buf,
      (text:gsub('%%', '%%%%'))
    )
  end
  local tabs = #vim.api.nvim_list_tabpages()
  local right = tabs > 1 and ('%%=%%#TabLine# tab %d/%d '):format(vim.fn.tabpagenr(), tabs) or ''
  return table.concat(out) .. '%#TabLineFill#%<' .. right
end

local function show(buf)
  M.focus_editor()
  vim.api.nvim_set_current_buf(buf)
end

function M.cycle(step)
  local bufs = M.list()
  if #bufs == 0 then
    return
  end
  local win = editor_win()
  local found = win and vim.fn.index(bufs, vim.api.nvim_win_get_buf(win)) + 1 or 0
  local idx = found > 0 and found or (step > 0 and 0 or 1)
  show(bufs[(idx - 1 + step) % #bufs + 1])
end

-- Like VS Code's Move Editor Left/Right, it stops at either end.
function M.move(step)
  local bufs = M.list()
  local win = editor_win()
  local idx = win and vim.fn.index(bufs, vim.api.nvim_win_get_buf(win)) + 1 or 0
  if idx == 0 then
    return
  end
  local buf = table.remove(bufs, idx)
  table.insert(bufs, math.max(1, math.min(#bufs + 1, idx + step)), buf)
  order = bufs
  vim.cmd.redrawtabline()
end

-- Puts the tabs for the files in `names` first, in that order.
function M.restore_order(names)
  local by_name = {}
  for _, buf in ipairs(M.list()) do
    by_name[vim.api.nvim_buf_get_name(buf)] = buf
  end
  order = vim
    .iter(names)
    :map(function(name)
      return by_name[name]
    end)
    :totable()
end

-- Windows showing `buf` switch to its neighbor in the tab bar (or an empty
-- buffer), so closing a file never closes a window. `force` discards unsaved
-- changes.
function M.close(buf, force)
  local win = editor_win()
  buf = buf or (win and vim.api.nvim_win_get_buf(win))
  if not buf then
    return
  end
  if vim.bo[buf].modified and not force then
    vim.notify('Unsaved changes in ' .. vim.fn.bufname(buf), vim.log.levels.ERROR)
    return
  end
  local bufs = M.list()
  local idx = vim.fn.index(bufs, buf) + 1
  local neighbor = bufs[idx + 1] or bufs[idx - 1] or vim.api.nvim_create_buf(true, false)
  for _, w in ipairs(vim.fn.win_findbuf(buf)) do
    vim.api.nvim_win_set_buf(w, neighbor)
  end
  if vim.api.nvim_buf_is_valid(buf) then
    vim.cmd.bdelete({ buf, bang = force })
  end
end

local function tab_bar_shown()
  local show = vim.o.showtabline
  return show == 2 or (show == 1 and #vim.api.nvim_list_tabpages() > 1)
end

-- A typed :q closes the file's tab, as in VSCodeVim. With at most one tab,
-- :q in the file or the file tree quits: sidebars and help aren't tabs.
-- Anywhere else (help, an outline, a split, the tree with tabs open), with the
-- tab bar hidden, and for :2q, scripts and <Cmd> mappings, :quit is built in.
local function typed_quit()
  if vim.v.event.abort then
    return
  end
  local ok, cmd = pcall(vim.api.nvim_parse_cmd, vim.fn.getcmdline(), {})
  if not ok or cmd.cmd ~= 'quit' or cmd.range or cmd.nextcmd ~= '' or not tab_bar_shown() then
    return
  end
  local buf, bufs = vim.api.nvim_get_current_buf(), M.list()
  local in_editor = is_editor(vim.api.nvim_get_current_win()) and vim.list_contains(bufs, buf)
  local editors = vim.tbl_filter(is_editor, vim.api.nvim_tabpage_list_wins(0))
  local close = in_editor and #bufs > 1 and #editors <= 1
  local quit = (in_editor or buf == vim.t.netrw_lexbufnr) and #bufs <= 1 and #editors <= 1
  if not close and not quit then
    return
  end
  -- vim.v.event is a copy, so setting a key on it from Lua does nothing.
  vim.cmd('let v:event.abort = v:true')
  if vim.bo[buf].modified and not cmd.bang then
    -- Scheduled, since a message now is cleared along with the command line.
    vim.schedule(function()
      vim.notify('E37: No write since last change (add ! to override)', vim.log.levels.ERROR)
    end)
  elseif quit then
    -- :quitall rather than closing the tree first, so the session reopens it.
    -- Typed after the command line closes, so its errors (unsaved changes in
    -- another file) show.
    local ex = #vim.api.nvim_list_tabpages() > 1 and 'tabclose' or 'quitall'
    vim.api.nvim_feedkeys(vim.keycode(('<Cmd>%s%s<CR>'):format(ex, cmd.bang and '!' or '')), 'in', false)
  else
    M.close(buf, cmd.bang)
  end
end

function M.click(buf, _, button)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if button == 'm' then
    M.close(buf)
  else
    show(buf)
  end
end

function M.setup()
  vim.o.showtabline = 2
  vim.o.tabline = "%!v:lua.require'aaron.editors'.tabline()"
  local redraw = vim.schedule_wrap(function()
    vim.cmd.redrawtabline()
  end)
  -- Neovim's own tabline redraws miss changes outside the current window,
  -- and BufDelete fires while the buffer is still listed, hence the schedule.
  vim.api.nvim_create_autocmd({ 'WinEnter', 'BufAdd', 'BufDelete', 'BufWipeout', 'BufFilePost' }, {
    callback = redraw,
  })
  vim.api.nvim_create_autocmd('OptionSet', { pattern = { 'modified', 'buflisted' }, callback = redraw })
  vim.api.nvim_create_autocmd('CmdlineLeave', { pattern = ':', callback = typed_quit })
end

return M
