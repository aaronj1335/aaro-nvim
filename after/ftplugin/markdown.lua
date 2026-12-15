-- Highlighting comes from the tree-sitter parser bundled with Neovim, and `gO`
-- is the built-in heading outline.

vim.opt_local.spell = true
-- Prose: no completion popup while typing (it still works with <C-n>/<C-x>).
vim.opt_local.autocomplete = false

if vim.fn.executable('pandoc') == 1 then
  local desc = 'Markdown: preview in browser (pandoc)'
  vim.api.nvim_buf_create_user_command(0, 'MarkdownPreview', function()
    require('aaron.markdown').preview()
  end, { desc = desc })
  vim.keymap.set('n', '<leader>m', '<Cmd>MarkdownPreview<CR>', { buffer = true, desc = desc })
end
