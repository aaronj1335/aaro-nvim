-- VS Code-style insert completion on top of Neovim's built-in 'autocomplete'
-- and vim.lsp.completion: suggestions open only while typing an identifier or
-- an LSP trigger character (never on a new/indented line, after whitespace or
-- punctuation, on entering insert mode, or on bare numbers), and <CR>/<Tab>
-- accept the highlighted or top item (<CR> inserts a newline when accepting
-- would make no change).

local M = {}

local lsp_source = "Fv:lua.require'aaron.completion'.lsp^10"
local trigger_timer = assert(vim.uv.new_timer())

local function cancel_pending(bufnr)
  trigger_timer:stop()
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = bufnr, method = 'textDocument/completion' })) do
    for id, req in pairs(client.requests) do
      if req.bufnr == bufnr and req.method == 'textDocument/completion' then
        client:cancel_request(id)
      end
    end
  end
end

local function trigger_clients(bufnr, char)
  local ids = {}
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = bufnr, method = 'textDocument/completion' })) do
    local provider = client.server_capabilities.completionProvider
    local chars = provider and provider.triggerCharacters
    if chars and vim.list_contains(chars, char) then
      ids[#ids + 1] = client.id
    end
  end
  return ids
end

-- 'autocomplete' is global-local: nil means "inherit the global value", while
-- explicit false (e.g. markdown) opts the buffer out and must stay false.
local function pause_autocomplete(buf)
  if not vim.b[buf]._ac_paused and vim.bo[buf].autocomplete ~= false and vim.o.autocomplete then
    vim.b[buf]._ac_saved = vim.bo[buf].autocomplete
    vim.b[buf]._ac_paused = true
    vim.bo[buf].autocomplete = false
  end
end

local function restore_autocomplete(buf)
  if vim.api.nvim_buf_is_valid(buf) and vim.b[buf]._ac_paused then
    vim.b[buf]._ac_paused = nil
    local saved = vim.b[buf]._ac_saved
    vim.b[buf]._ac_saved = nil
    vim.bo[buf].autocomplete = saved
  end
end

-- 'complete' function sources run even on whitespace/punctuation (col > 1),
-- where vim.lsp.omnifunc sends Invoked and servers like pyright return every
-- symbol starting with `False`. Gate automatic runs to identifier prefixes;
-- manual <C-n> and <C-x><C-o> still query anywhere.
function M.lsp(findstart, base)
  if findstart == 1 and vim.fn.complete_info({ 'auto' }).auto == 1 then
    local col = vim.api.nvim_win_get_cursor(0)[2]
    local before = vim.api.nvim_get_current_line():sub(1, col)
    if not before:match('[%a_][%w_]*$') then
      return -3
    end
  end
  return vim.lsp.omnifunc(findstart, base)
end

-- Mirrors VS Code's editor.acceptSuggestionOnEnter: "smart" so pressing <CR>
-- after typing a complete word like `pass` or `return x` inserts a newline
-- instead of replacing the word with itself.
local function is_noop_match(item)
  if not item or not item.word or item.word == '' then
    return false
  end
  local col = vim.api.nvim_win_get_cursor(0)[2]
  local before = vim.api.nvim_get_current_line():sub(1, col)
  local word = item.word
  if not vim.endswith(before, word) then
    return false
  end
  if #before > #word and before:sub(#before - #word, #before - #word):match('[%w_]') then
    return false
  end
  local lsp_item = vim.tbl_get(item, 'user_data', 'nvim', 'lsp', 'completion_item')
  if lsp_item then
    if lsp_item.insertTextFormat == vim.lsp.protocol.InsertTextFormat.Snippet then
      return false
    end
    if lsp_item.additionalTextEdits and #lsp_item.additionalTextEdits > 0 then
      return false
    end
    if lsp_item.command then
      return false
    end
    -- Pyright marks auto-imports via data.autoImportText and labelDetails.description (menu).
    if type(lsp_item.data) == 'table' and lsp_item.data.autoImportText then
      return false
    end
    if (item.menu or '') ~= '' then
      return false
    end
  end
  return true
end

function M.accept(key)
  if vim.fn.pumvisible() == 0 then
    return key
  end
  local info = vim.fn.complete_info({ 'selected', 'matches' })
  if info.selected ~= -1 then
    return '<C-y>'
  end
  if key == '<CR>' and is_noop_match(info.matches[1]) then
    return '<C-e><CR>'
  end
  return '<C-n><C-y>'
end

function M.attach(client, buf)
  if not client:supports_method('textDocument/completion', buf) then
    return
  end
  -- autotrigger stays off: Neovim's built-in InsertCharPre re-triggers
  -- incomplete lists (which pyright returns) even on space/colon/parens and
  -- ignores trigger characters while an identifier popup is still visible.
  vim.lsp.completion.enable(true, client.id, buf)
  if not vim.bo[buf].complete:find(lsp_source, 1, true) then
    vim.bo[buf].complete = lsp_source .. ',' .. vim.bo[buf].complete
  end
end

function M.setup()
  vim.o.autocomplete = true
  vim.o.complete = '.^5,w^5,b^5,u^5'
  vim.o.completeopt = 'menuone,noselect,popup,fuzzy'

  -- <CR> and <Tab> accept, as in VS Code. 'autocomplete' forces 'completeopt'
  -- noselect, so nothing is highlighted until <Down>; with nothing highlighted,
  -- they take the top item, which VS Code would have preselected.
  for _, key in ipairs({ '<CR>', '<Tab>' }) do
    vim.keymap.set('i', key, function()
      return M.accept(key)
    end, { expr = true, desc = 'Accept completion item' })
  end

  local group = vim.api.nvim_create_augroup('aaron.completion', { clear = true })

  -- Don't open completions simply from entering insert mode (A/a/i/o) before a
  -- character is typed.
  vim.api.nvim_create_autocmd('InsertEnter', {
    group = group,
    callback = function(ev)
      pause_autocomplete(ev.buf)
    end,
  })

  vim.api.nvim_create_autocmd('InsertCharPre', {
    group = group,
    callback = function(ev)
      local buf = ev.buf
      local char = vim.v.char
      local col = vim.api.nvim_win_get_cursor(0)[2]
      local before = vim.api.nvim_get_current_line():sub(1, col) .. char
      if before:match('[%a_][%w_]*$') then
        restore_autocomplete(buf)
      else
        pause_autocomplete(buf)
      end

      -- Cancel in-flight completion requests so a slow response for an earlier
      -- word can't arrive after space/punctuation and open a full symbol list.
      cancel_pending(buf)

      local tclients = trigger_clients(buf, char)
      if #tclients > 0 then
        trigger_timer:start(
          25,
          0,
          vim.schedule_wrap(function()
            if not vim.api.nvim_buf_is_valid(buf) or vim.api.nvim_get_current_buf() ~= buf then
              return
            end
            if not vim.startswith(vim.api.nvim_get_mode().mode, 'i') then
              return
            end
            local c = vim.api.nvim_win_get_cursor(0)[2]
            local line = vim.api.nvim_get_current_line()
            if c < #char or line:sub(c - #char + 1, c) ~= char then
              return
            end
            vim.lsp.completion.get({
              client_id = tclients,
              ctx = {
                triggerKind = vim.lsp.protocol.CompletionTriggerKind.TriggerCharacter,
                triggerCharacter = char,
              },
            })
          end)
        )
      elseif vim.fn.pumvisible() ~= 0 and char:match('[%w_]') then
        trigger_timer:start(
          25,
          0,
          vim.schedule_wrap(function()
            if not vim.api.nvim_buf_is_valid(buf) or vim.api.nvim_get_current_buf() ~= buf then
              return
            end
            if not vim.startswith(vim.api.nvim_get_mode().mode, 'i') or vim.fn.pumvisible() == 0 then
              return
            end
            -- vim.lsp.completion.get() is a no-op when the last list was complete.
            vim.lsp.completion.get({
              ctx = {
                triggerKind = vim.lsp.protocol.CompletionTriggerKind.TriggerForIncompleteCompletions,
              },
            })
          end)
        )
      end
    end,
  })

  vim.api.nvim_create_autocmd({ 'InsertLeave', 'BufLeave' }, {
    group = group,
    callback = function(ev)
      cancel_pending(ev.buf)
      restore_autocomplete(ev.buf)
    end,
  })
end

return M
