-- Outline of a beancount ledger from org-style `*` headers, a port of the
-- DocumentSymbolProvider in vscode-aaronsbeancountutils. It feeds an
-- in-process LSP server (so Quick Open's `@` lists headers), the `gO` sidebar
-- (without "statement" headers, like VS Code's outline.showConstants: false)
-- and 'foldexpr'.

local M = {}

local SymbolKind = vim.lsp.protocol.SymbolKind

local function level(text)
  local stars = text:match('^%*+')
  return stars and #stars or 0
end

-- LSP document symbols (0-based positions, UTF-8 bytes).
function M.symbols(lines)
  local last = math.max(#lines - 1, 0)
  local doc_end = { line = last, character = #(lines[last + 1] or '') }
  local root = { children = {} }
  local stack, levels = { root }, { 0 }
  for i, text in ipairs(lines) do
    local lvl = level(text)
    if lvl > 0 then
      local lnum = i - 1
      local name = vim.trim((text:gsub('^%*+ ', '', 1)))
      while levels[#levels] >= lvl do
        table.remove(levels)
        table.remove(stack).range['end'] = { line = lnum - 1, character = #lines[i - 1] }
      end
      local symbol = {
        name = name,
        detail = '',
        kind = name:lower():find('statement', 1, true) and SymbolKind.Constant
          or lvl == 1 and SymbolKind.Class
          or SymbolKind.Function,
        range = { start = { line = lnum, character = 0 }, ['end'] = doc_end },
        selectionRange = {
          start = { line = lnum, character = math.max(#text - #name, 0) },
          ['end'] = { line = lnum, character = #text },
        },
        children = {},
      }
      table.insert(stack[#stack].children, symbol)
      table.insert(stack, symbol)
      table.insert(levels, lvl)
    end
  end
  return root.children
end

local function buf_symbols(buf)
  return M.symbols(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
end

-- `cmd` for vim.lsp.config: answers initialize, documentSymbol and shutdown.
function M.server(dispatchers)
  local closing = false
  local request_id = 0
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
      callback(nil, vim.api.nvim_buf_is_loaded(buf) and buf_symbols(buf) or {})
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

function M.foldexpr()
  local lvl = level(vim.fn.getline(vim.v.lnum))
  return lvl > 0 and ('>' .. lvl) or '='
end

-- Sidebar --------------------------------------------------------------------

-- Headers indented by depth, without "statement" headers or anything under them.
local function sidebar_items(buf)
  local items = {}
  local function walk(symbols, depth)
    for _, s in ipairs(symbols) do
      if s.kind ~= SymbolKind.Constant then
        items[#items + 1] = { bufnr = buf, lnum = s.range.start.line + 1, col = 1, text = ('  '):rep(depth) .. s.name }
        walk(s.children, depth + 1)
      end
    end
  end
  walk(buf_symbols(buf), 0)
  return items
end

-- 'quickfixtextfunc': only the indented header.
function M.sidebar_text(info)
  local items = vim.fn.getloclist(info.winid, { id = info.id, items = 1 }).items
  return vim.tbl_map(function(item)
    return item.text
  end, vim.list_slice(items, info.start_idx, info.end_idx))
end

local function has_sidebar_list(win)
  local ctx = vim.fn.getloclist(win, { context = 1 }).context
  return type(ctx) == 'table' and ctx.beancount_outline ~= nil
end

local function set_list(win, buf, action)
  vim.fn.setloclist(win, {}, action, {
    title = 'Outline: ' .. vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ':t'),
    items = sidebar_items(buf),
    context = { beancount_outline = buf },
    quickfixtextfunc = "v:lua.require'aaron.beancount.outline'.sidebar_text",
  })
end

function M.open_sidebar()
  local win = vim.api.nvim_get_current_win()
  local cursor = vim.api.nvim_win_get_cursor(win)[1]
  set_list(win, vim.api.nvim_get_current_buf(), has_sidebar_list(win) and 'r' or ' ')
  vim.cmd('leftabove vertical lopen 32')
  vim.cmd('setlocal winfixwidth nowrap nonumber norelativenumber signcolumn=no')
  local idx = 1
  for i, item in ipairs(vim.fn.getloclist(win)) do
    if item.lnum <= cursor then
      idx = i
    end
  end
  vim.api.nvim_win_set_cursor(0, { idx, 0 })
end

-- So the sidebar follows the editor from one ledger to the next.
function M.refresh_sidebars(buf)
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    if has_sidebar_list(win) then
      set_list(win, buf, 'r')
    end
  end
end

return M
