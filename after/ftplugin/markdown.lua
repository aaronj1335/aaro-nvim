-- Highlighting comes from the tree-sitter parser bundled with Neovim, and `gO`
-- is the built-in heading outline.

local buf = vim.api.nvim_get_current_buf()
local ft = require('aaron.ftplugin')

vim.opt_local.spell = true
-- Prose: no completion popup while typing (it still works with <C-n>/<C-x>).
vim.opt_local.autocomplete = false
ft.undo(buf, 'setlocal spell< autocomplete<')

if vim.fn.executable('pandoc') == 1 then
  ft.command(buf, 'MarkdownPreview', function()
    require('aaron.markdown').preview()
  end, { desc = 'Markdown: preview in browser (pandoc)' })
  ft.map(buf, 'n', '<leader>m', '<Cmd>MarkdownPreview<CR>', 'Markdown: preview in browser (pandoc)')
end
