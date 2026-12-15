-- beancount-lsp: diagnostics, completion and semantic tokens (the only
-- beancount highlighting here). Besides syntax errors, its diagnostics come
-- from Beancount run on the saved ledger, so they change when you write.

local project = require('aaron.project')

-- By project root, the file that started its server: the main file unless
-- vim.g.beancount_main says otherwise. Kept from root_dir because the client
-- starts in a later event-loop turn, when another buffer may be current.
local opened_from = {}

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
    -- Dropped: the server's own "inference" check balances each currency's
    -- units on their own, ignoring cost and price, so it flags valid trades
    -- like `10 GOOG {100 USD}` against `-1000 USD`. The "pyo3" diagnostics
    -- come from Beancount itself (what bean-check reports) and are kept.
    ['textDocument/publishDiagnostics'] = function(err, result, ctx)
      if result then
        result.diagnostics = vim.tbl_filter(function(d)
          return d.source ~= 'beancount (inference)'
        end, result.diagnostics)
      end
      return vim.lsp.diagnostic.on_publish_diagnostics(err, result, ctx)
    end,
  },

  before_init = function(params, config)
    local main = require('aaron.beancount').main_file(config.root_dir, opened_from[config.root_dir])
    -- The server rejects a missing or non-object initializationOptions.
    params.initializationOptions = main and { root_file = main } or vim.empty_dict()
  end,
}
