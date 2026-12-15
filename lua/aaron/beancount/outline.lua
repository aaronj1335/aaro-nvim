--- Outline of a beancount ledger from org-style `*` headers.
---
--- A port of the DocumentSymbolProvider in vscode-aaronsbeancountutils
--- (`levelFromLine`, `SymbolProvider`, `symbolKind`). The same parser feeds:
--- - an in-process LSP server answering textDocument/documentSymbol, so Quick
---   Open's `@` prefix and vim.lsp.buf.document_symbol() list the headers;
--- - a location-list sidebar (buffer-local `gO`), which hides "statement"
---   headers like VS Code's `outline.showConstants: false`;
--- - a header-level 'foldexpr'.
---
--- Needs nothing outside Neovim, so it works in any beancount buffer.

local M = {}

local SymbolKind = vim.lsp.protocol.SymbolKind

--- Number of leading `*` characters.
--- @param text string
--- @return integer
function M.level(text)
  local stars = text:match('^%*+')
  return stars and #stars or 0
end

--- @param name string
--- @param level integer
--- @return integer
local function symbol_kind(name, level)
  if name:lower():find('statement', 1, true) then
    return SymbolKind.Constant
  end
  if level <= 1 then
    return SymbolKind.Class
  end
  return SymbolKind.Function
end

--- @class aaron.OutlineSymbol: lsp.DocumentSymbol
--- @field level integer
--- @field children aaron.OutlineSymbol[]

--- Header symbols for a list of lines (positions are 0-based, UTF-8 bytes).
--- @param lines string[]
--- @return aaron.OutlineSymbol[]
function M.symbols(lines)
  local last = math.max(#lines - 1, 0)
  local doc_end = { line = last, character = #(lines[last + 1] or '') }
  local root = { level = 0, children = {} }
  local stack = { root }

  for i, text in ipairs(lines) do
    local lnum = i - 1
    local level = M.level(text)
    if level > 0 then
      local name = vim.trim((text:gsub('^%*+ ', '', 1)))

      while #stack > 1 and stack[#stack].level >= level do
        local popped = table.remove(stack)
        popped.range['end'] = { line = lnum - 1, character = #lines[i - 1] }
      end

      local symbol = {
        name = name,
        detail = '',
        kind = symbol_kind(name, level),
        level = level,
        range = { start = { line = lnum, character = 0 }, ['end'] = doc_end },
        selectionRange = {
          start = { line = lnum, character = math.max(#text - #name, 0) },
          ['end'] = { line = lnum, character = #text },
        },
        children = {},
      }
      table.insert(stack[#stack].children, symbol)
      table.insert(stack, symbol)
    end
  end

  return root.children
end

--- @param buf integer
--- @return aaron.OutlineSymbol[]
function M.buf_symbols(buf)
  return M.symbols(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
end

-- In-process LSP server ------------------------------------------------------

--- `cmd` for vim.lsp.config: answers initialize, documentSymbol and shutdown.
--- @param dispatchers vim.lsp.rpc.Dispatchers
--- @return vim.lsp.rpc.PublicClient
function M.server(dispatchers)
  local closing = false
  local request_id = 0

  local function strip(symbols)
    local out = {}
    for _, s in ipairs(symbols) do
      out[#out + 1] = {
        name = s.name,
        detail = s.detail,
        kind = s.kind,
        range = s.range,
        selectionRange = s.selectionRange,
        children = strip(s.children),
      }
    end
    return out
  end

  local methods = {
    initialize = function(_, callback)
      callback(nil, {
        capabilities = { documentSymbolProvider = true, positionEncoding = 'utf-8' },
        serverInfo = { name = 'beancount_outline' },
      })
    end,
    shutdown = function(_, callback)
      callback(nil, nil)
    end,
    ['textDocument/documentSymbol'] = function(params, callback)
      local buf = vim.uri_to_bufnr(params.textDocument.uri)
      if not vim.api.nvim_buf_is_loaded(buf) then
        return callback(nil, {})
      end
      callback(nil, strip(M.buf_symbols(buf)))
    end,
  }

  return {
    request = function(method, params, callback)
      local handler = methods[method]
      if handler then
        handler(params, callback)
      elseif callback then
        callback({ code = vim.lsp.protocol.ErrorCodes.MethodNotFound, message = method }, nil)
      end
      request_id = request_id + 1
      return true, request_id
    end,
    notify = function(method)
      if method == 'exit' then
        dispatchers.on_exit(0, 15)
      end
      return true
    end,
    is_closing = function()
      return closing
    end,
    terminate = function()
      closing = true
    end,
  }
end

-- Folding --------------------------------------------------------------------

--- 'foldexpr': a header starts a fold at its level.
--- @return string
function M.foldexpr()
  local level = M.level(vim.fn.getline(vim.v.lnum))
  return level > 0 and ('>' .. level) or '='
end

-- Sidebar --------------------------------------------------------------------

local WIDTH = 32

--- Location-list items for the sidebar: headers indented by level, with
--- "statement" headers (and anything under them) left out.
--- @param buf integer
--- @return vim.quickfix.entry[]
function M.sidebar_items(buf)
  local items = {}
  local function walk(symbols)
    for _, s in ipairs(symbols) do
      if s.kind ~= SymbolKind.Constant then
        items[#items + 1] = {
          bufnr = buf,
          lnum = s.range.start.line + 1,
          col = 1,
          text = string.rep('  ', s.level - 1) .. s.name,
        }
        walk(s.children)
      end
    end
  end
  walk(M.buf_symbols(buf))
  return items
end

--- 'quickfixtextfunc' for the sidebar: show only the (indented) header text.
--- @param info { quickfix: integer, winid: integer, id: integer, start_idx: integer, end_idx: integer }
--- @return string[]
function M.sidebar_text(info)
  local list = vim.fn.getloclist(info.winid, { id = info.id, items = 1 })
  local out = {}
  for i = info.start_idx, info.end_idx do
    out[#out + 1] = list.items[i].text
  end
  return out
end

--- @param win integer
--- @return boolean
local function has_sidebar_list(win)
  local ctx = vim.fn.getloclist(win, { context = 1 }).context
  return type(ctx) == 'table' and ctx.beancount_outline ~= nil
end

--- @param win integer
--- @param buf integer
--- @param action ' '|'r'
local function set_list(win, buf, action)
  vim.fn.setloclist(win, {}, action, {
    title = 'Outline: ' .. vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ':t'),
    items = M.sidebar_items(buf),
    context = { beancount_outline = buf },
    quickfixtextfunc = "v:lua.require'aaron.beancount.outline'.sidebar_text",
  })
end

--- Open (or refresh and focus) the outline sidebar for the current window.
function M.open_sidebar()
  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_get_current_buf()
  local cursor = vim.api.nvim_win_get_cursor(win)[1]

  set_list(win, buf, has_sidebar_list(win) and 'r' or ' ')
  vim.cmd(('leftabove vertical lopen %d'):format(WIDTH))

  local list_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_width(list_win, WIDTH)
  vim.wo[list_win][0].winfixwidth = true
  vim.wo[list_win][0].wrap = false
  vim.wo[list_win][0].number = false
  vim.wo[list_win][0].relativenumber = false
  vim.wo[list_win][0].signcolumn = 'no'

  local idx = 0
  for i, item in ipairs(vim.fn.getloclist(win)) do
    if item.lnum <= cursor then
      idx = i
    end
  end
  if idx > 0 then
    vim.api.nvim_win_set_cursor(list_win, { idx, 0 })
  end
end

--- Point the outline sidebars of windows showing `buf` at `buf`'s current
--- headers (called after writing `buf` and when a window switches to it, so
--- the sidebar follows the editor from one ledger to the next).
--- @param buf integer
function M.refresh_sidebars(buf)
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    if has_sidebar_list(win) then
      set_list(win, buf, 'r')
    end
  end
end

return M
