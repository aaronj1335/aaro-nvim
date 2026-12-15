local project = require('aaron.project')

return {
  cmd = project.lsp_cmd('ruff', { 'server' }),
  filetypes = { 'python' },
  root_dir = project.lsp_root('ruff'),
  on_attach = function(client)
    -- Leave hover to pyright.
    client.server_capabilities.hoverProvider = false
  end,
}
