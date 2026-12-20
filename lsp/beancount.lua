-- beancount-lsp: diagnostics, completion and semantic tokens (the only
-- beancount highlighting here). Besides syntax errors, its diagnostics come
-- from Beancount run on the saved ledger, so they change when you write.

local project = require('aaron.project')

-- By project root, the file that started its server: the main file unless
-- vim.g.beancount_main says otherwise. Kept from root_dir because the client
-- starts in a later event-loop turn, when another buffer may be current.
local opened_from = {}

-- Dropped: the server's own "inference" check balances each currency's
-- units on their own, ignoring cost and price, so it flags valid trades
-- like `10 GOOG {100 USD}` against `-1000 USD`. The "pyo3" diagnostics
-- come from Beancount itself (what bean-check reports) and are kept.
local function keep_diagnostics(list)
  return vim.tbl_filter(function(d)
    return d.source ~= 'beancount (inference)'
  end, list)
end

return {
  filetypes = { 'beancount' },

  root_dir = function(bufnr, on_dir)
    local env = project.env(bufnr)
    if not project.exe(env, 'beancount-lsp') then
      return
    end
    local file = vim.api.nvim_buf_get_name(bufnr)
    if file ~= '' and not opened_from[env.root] then
      opened_from[env.root] = file
    end
    on_dir(env.root)
  end,

  cmd = project.lsp_cmd('beancount-lsp'),

  handlers = {
    ['textDocument/publishDiagnostics'] = function(err, result, ctx)
      if result and result.diagnostics then
        result.diagnostics = keep_diagnostics(result.diagnostics)
      end
      return vim.lsp.diagnostic.on_publish_diagnostics(err, result, ctx)
    end,
    -- beancount-lsp 0.0.18+ uses LSP 3.17 pull diagnostics.
    ['textDocument/diagnostic'] = function(err, result, ctx)
      if result then
        if result.items then
          result.items = keep_diagnostics(result.items)
        end
        for _, related in pairs(result.relatedDocuments or {}) do
          if related.items then
            related.items = keep_diagnostics(related.items)
          end
        end
      end
      return vim.lsp.diagnostic.on_diagnostic(err, result, ctx)
    end,
  },

  before_init = function(params, config)
    local main = require('aaron.beancount').main_file(config.root_dir, opened_from[config.root_dir])
    -- The server rejects a missing or non-object initializationOptions.
    params.initializationOptions = main and { root_file = main } or vim.empty_dict()
  end,
}
