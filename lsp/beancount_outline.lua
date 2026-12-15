-- In-process server: a ledger's `*` headers as document symbols
-- (lua/aaron/beancount/outline.lua). Without a root_dir, all ledgers share one
-- client.
return {
  cmd = function(dispatchers)
    return require('aaron.beancount.outline').server(dispatchers)
  end,
  filetypes = { 'beancount' },
}
