local project = require('aaron.project')

-- No settings: pyright finds the venv's Python on the PATH that lsp_cmd sets,
-- and its defaults are VS Code's "standard" type checking with auto search
-- paths. A python.analysis section without autoSearchPaths turns those off.
return {
  cmd = project.lsp_cmd('pyright-langserver', { '--stdio' }),
  filetypes = { 'python' },
  root_dir = project.lsp_root('pyright-langserver'),
}
