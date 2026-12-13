-- ruff's language server (lint + format), from the project environment only
-- (`uv add --dev ruff`). Runs alongside pyright.
local project = require('aaron.project')

---@type vim.lsp.Config
return {
  cmd = project.lsp_cmd('ruff', { 'server' }),
  filetypes = { 'python' },
  root_dir = project.lsp_root('ruff'),
  on_attach = function(client)
    -- Leave hover to pyright.
    client.server_capabilities.hoverProvider = false
  end,
}
