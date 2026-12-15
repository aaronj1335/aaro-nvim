--- Cmd-Shift-P command palette.
---
--- Lists every normal-mode keymap and Lua user command that has a description
--- (buffer-local ones first, so e.g. beancount actions only show up in
--- ledgers), plus a few curated actions. Rows look like `Title   <key>`, are
--- picked with vim.ui.select (fzf-lua when available), and run on <CR>.
---
--- Like VS Code's "recently used", the commands you ran last are listed
--- first, also in later sessions.

local M = {}

--- Titles of the commands run last, most recent first. 'shada' saves
--- all-caps globals (its `!` flag, on by default), which keeps them across
--- sessions.
local RECENT = 'AARON_PALETTE_RECENT'
local MAX_RECENT = 50

--- @return string[]
function M.recent()
  local recent = vim.g[RECENT]
  return type(recent) == 'table' and recent or {}
end

--- @param title string
function M.remember(title)
  vim.g[RECENT] = require('aaron.mru').touch(M.recent(), title, MAX_RECENT)
end

--- @class aaron.PaletteItem
--- @field title string
--- @field key string Key or command shown next to the title.
--- @field run fun()

--- @return aaron.PaletteItem[]
local function curated()
  local qo = require('aaron.quickopen')
  local items = {
    { title = 'Find files', key = '', run = qo.files },
    { title = 'Search in files', key = '', run = qo.live_grep },
    { title = 'Open buffers', key = '', run = qo.buffers },
    { title = 'Go to symbol in buffer', key = '', run = qo.document_symbols },
    { title = 'Go to symbol in workspace', key = '', run = qo.workspace_symbols },
    { title = 'Diagnostics list', key = '', run = qo.diagnostics },
    {
      title = 'Format document',
      key = '',
      run = function()
        vim.lsp.buf.format()
      end,
    },
    {
      title = 'Toggle inlay hints',
      key = '',
      run = function()
        local filter = { bufnr = 0 }
        vim.lsp.inlay_hint.enable(not vim.lsp.inlay_hint.is_enabled(filter), filter)
      end,
    },
    {
      title = 'Toggle spell checking',
      key = '',
      run = function()
        vim.wo.spell = not vim.wo.spell
      end,
    },
    {
      title = 'Copy file path (relative)',
      key = '',
      run = function()
        local path = vim.fn.expand('%:.')
        pcall(vim.fn.setreg, '+', path)
        vim.fn.setreg('"', path)
        vim.api.nvim_echo({ { 'Copied ' .. path } }, false, {})
      end,
    },
    {
      title = 'Update plugins',
      key = '',
      run = function()
        vim.pack.update()
      end,
    },
  }
  return items
end

--- @param lhs string
--- @return boolean
local function skip_lhs(lhs)
  return lhs:find('<Plug>', 1, true) ~= nil
    or lhs:find('<SNR>', 1, true) ~= nil
    or lhs:find('Mouse>', 1, true) ~= nil
end

--- @param maps vim.api.keyset.get_keymap[]
--- @param out aaron.PaletteItem[]
local function add_keymaps(maps, out)
  table.sort(maps, function(a, b)
    return (a.desc or '') < (b.desc or '')
  end)
  for _, map in ipairs(maps) do
    if map.desc and map.desc ~= '' and not skip_lhs(map.lhs) then
      local keys = map.lhsraw or vim.keycode(map.lhs)
      out[#out + 1] = {
        title = map.desc,
        key = vim.fn.keytrans(keys),
        run = function()
          vim.api.nvim_feedkeys(keys, 'm', false)
        end,
      }
    end
  end
end

--- @param cmds table<string, vim.api.keyset.command_info>
--- @param out aaron.PaletteItem[]
local function add_commands(cmds, out)
  local names = vim.tbl_keys(cmds)
  table.sort(names)
  for _, name in ipairs(names) do
    local cmd = cmds[name]
    -- For Lua commands, `definition` is the description.
    if cmd.callback and cmd.definition and cmd.definition ~= '' then
      out[#out + 1] = {
        title = cmd.definition,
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

--- All palette items for a buffer, without duplicate titles, recently run
--- ones first.
--- @param buf? integer
--- @return aaron.PaletteItem[]
function M.items(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  local all = {}
  add_keymaps(vim.api.nvim_buf_get_keymap(buf, 'n'), all)
  add_commands(vim.api.nvim_buf_get_commands(buf, {}), all)
  vim.list_extend(all, curated())
  add_keymaps(vim.api.nvim_get_keymap('n'), all)
  add_commands(vim.api.nvim_get_commands({ builtin = false }), all)

  local seen, items = {}, {}
  for _, item in ipairs(all) do
    if not seen[item.title] then
      seen[item.title] = true
      items[#items + 1] = item
    end
  end
  local front, rest = require('aaron.mru').partition(items, M.recent(), function(item)
    return item.title
  end)
  return vim.list_extend(front, rest)
end

--- @param item aaron.PaletteItem
--- @param width integer
--- @return string
function M.format(item, width)
  if item.key == '' then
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
  width = math.min(width, 60)
  vim.ui.select(items, {
    prompt = 'Command palette',
    format_item = function(item)
      return M.format(item, width)
    end,
  }, function(item)
    if item then
      M.remember(item.title)
      item.run()
    end
  end)
end

return M
