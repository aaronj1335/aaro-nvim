-- pyright, from the project environment only (`uv add --dev pyright`).
local project = require('aaron.project')

---@type vim.lsp.Config
return {
  cmd = project.lsp_cmd('pyright-langserver', { '--stdio' }),
  filetypes = { 'python' },
  root_dir = project.lsp_root('pyright-langserver'),
  on_init = function(client)
    local env = client.root_dir and project.env_at(client.root_dir)
    if env then
      client.settings = vim.tbl_deep_extend('force', client.settings or {}, {
        python = { pythonPath = env.python },
      })
      client:notify('workspace/didChangeConfiguration', { settings = client.settings })
    end
  end,
  settings = {
    python = {
      -- VS Code had "python.analysis.typeCheckingMode": "standard".
      analysis = { typeCheckingMode = 'standard', autoSearchPaths = true },
    },
  },
}
