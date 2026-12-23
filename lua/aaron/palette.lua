-- Cmd-Shift-P command palette: every normal-mode keymap and Lua user command
-- that has a description (buffer-local ones first), plus a few curated
-- actions. Like VS Code, the commands you ran last come first, also in later
-- sessions.

local M = {}

-- 'shada' keeps all-caps globals across sessions (its `!` flag, on by default).
local RECENT = 'AARON_PALETTE_RECENT'

function M.recent()
  return vim.g[RECENT] or {}
end

function M.remember(title)
  local recent = { title }
  for _, t in ipairs(M.recent()) do
    if t ~= title and #recent < 50 then
      recent[#recent + 1] = t
    end
  end
  vim.g[RECENT] = recent
end

local function curated()
  local qo = require('aaron.quickopen')
  local pickers = qo.has_fzf()
      and {
        { title = 'Find files', run = qo.files },
        { title = 'Search in files', run = qo.live_grep },
        { title = 'Open buffers', run = qo.buffers },
        { title = 'Go to symbol in workspace', run = qo.workspace_symbols },
        { title = 'Diagnostics list', run = qo.diagnostics },
      }
    or {}
  local items = vim.list_extend(pickers, {
    { title = 'Format document', run = vim.lsp.buf.format },
    {
      title = 'Toggle inlay hints',
      run = function()
        local filter = { bufnr = 0 }
        vim.lsp.inlay_hint.enable(not vim.lsp.inlay_hint.is_enabled(filter), filter)
      end,
    },
    {
      title = 'Toggle spell checking',
      run = function()
        vim.wo.spell = not vim.wo.spell
      end,
    },
    {
      title = 'Copy file path (relative)',
      run = function()
        local path = vim.fn.expand('%:.')
        vim.fn.setreg('"', path)
        if vim.fn.has('clipboard') == 1 then
          vim.fn.setreg('+', path)
        end
        vim.api.nvim_echo({ { 'Copied ' .. path } }, false, {})
      end,
    },
    { title = 'Update plugins', run = vim.pack.update },
  })
  if package.loaded.dap then
    items[#items + 1] = {
      title = 'Debug: rerun last',
      run = function()
        require('aaron.dap').run_last()
      end,
    }
    if vim.fn.exists(':DebugTerminal') == 0 then
      items[#items + 1] = {
        title = 'Debug: toggle terminal',
        run = function()
          require('aaron.dap').toggle_terminal()
        end,
      }
    end
  end
  return items
end

local function add_keymaps(maps, out)
  table.sort(maps, function(a, b)
    return (a.desc or '') < (b.desc or '')
  end)
  for _, map in ipairs(maps) do
    local lhs = map.lhs
    if (map.desc or '') ~= '' and not (lhs:find('<Plug>') or lhs:find('<SNR>') or lhs:find('Mouse>')) then
      local keys = map.lhsraw or vim.keycode(lhs)
      out[#out + 1] = {
        title = map.desc,
        -- keytrans writes a plain < as <lt> (g< would read g<lt>).
        key = (vim.fn.keytrans(keys):gsub('<lt>', '<')),
        run = function()
          vim.api.nvim_feedkeys(keys, 'm', false)
        end,
      }
    end
  end
end

local function add_commands(cmds, out)
  for name, cmd in vim.spairs(cmds) do
    local desc = (cmd.desc and cmd.desc ~= '') and cmd.desc or (cmd.definition or '')
    if cmd.callback and desc ~= '' then
      out[#out + 1] = {
        title = desc,
        key = ':' .. name,
        run = function()
          if cmd.nargs == '1' or cmd.nargs == '+' then
            vim.api.nvim_feedkeys(':' .. name .. ' ', 'n', false)
          else
            vim.cmd(name)
          end
        end,
      }
    end
  end
end

function M.items(buf)
  buf = buf or 0
  local all = {}
  add_keymaps(vim.api.nvim_buf_get_keymap(buf, 'n'), all)
  add_commands(vim.api.nvim_buf_get_commands(buf, {}), all)
  vim.list_extend(all, curated())
  add_keymaps(vim.api.nvim_get_keymap('n'), all)
  add_commands(vim.api.nvim_get_commands({ builtin = false }), all)

  local items = vim.list.unique(all, 'title')
  local rank = {}
  for i, title in ipairs(M.recent()) do
    rank[title] = i
  end
  local front, rest = {}, {}
  for _, item in ipairs(items) do
    table.insert(rank[item.title] and front or rest, item)
  end
  table.sort(front, function(a, b)
    return rank[a.title] < rank[b.title]
  end)
  return vim.list_extend(front, rest)
end

function M.format(item, width)
  if not item.key then
    return item.title
  end
  local pad = math.max(width - vim.api.nvim_strwidth(item.title), 1)
  return item.title .. string.rep(' ', pad + 2) .. item.key
end

function M.open()
  local items = M.items()
  local width = 0
  for _, item in ipairs(items) do
    width = math.max(width, vim.api.nvim_strwidth(item.title))
  end
  vim.ui.select(items, {
    prompt = 'Command palette',
    format_item = function(item)
      return M.format(item, math.min(width, 60))
    end,
  }, function(item)
    if item then
      M.remember(item.title)
      item.run()
    end
  end)
end

return M
