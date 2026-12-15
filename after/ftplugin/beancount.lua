-- Beancount ledgers.
--
-- Always (no dependencies): comment string, header folds, `gO` outline
-- sidebar. Only when the ledger's project environment has beancount
-- installed: :BeanCalc and :BeanDoctor (and the language server, see
-- lsp/beancount.lua). Re-open the buffer (:e) after installing it.

local buf = vim.api.nvim_get_current_buf()
local ft = require('aaron.ftplugin')
local outline = require('aaron.beancount.outline')
local project = require('aaron.project')

vim.bo.commentstring = '; %s'
vim.opt_local.foldmethod = 'expr'
vim.opt_local.foldexpr = "v:lua.require'aaron.beancount.outline'.foldexpr()"
vim.opt_local.foldlevel = 99
ft.undo(buf, 'setlocal commentstring< foldmethod< foldexpr< foldlevel<')

ft.map(buf, 'n', 'gO', outline.open_sidebar, 'Beancount: outline sidebar')

local group = vim.api.nvim_create_augroup('aaron.beancount.' .. buf, { clear = true })
vim.api.nvim_create_autocmd({ 'BufWritePost', 'BufWinEnter' }, {
  group = group,
  buffer = buf,
  desc = 'Refresh the beancount outline sidebar',
  callback = function()
    outline.refresh_sidebars(buf)
  end,
})
ft.undo(buf, ('silent! autocmd! aaron.beancount.%d'):format(buf))

local env = project.env(buf)
if project.exe(env, 'bean-check') then
  ft.command(buf, 'BeanCalc', function()
    require('aaron.beancount.calc').run(buf)
  end, { desc = 'Beancount: calculate line, copy result' })
  ft.map(buf, 'n', '<leader>c', '<Cmd>BeanCalc<CR>', 'Beancount: calculate line, copy result')

  if project.exe(env, 'bean-doctor') then
    local doctor = require('aaron.beancount.doctor')
    ft.command(buf, 'BeanDoctor', function(opts)
      doctor.run({ buf = buf, sub = opts.args, line1 = opts.line1, line2 = opts.line2 })
    end, {
      nargs = '?',
      range = true,
      complete = function(arglead)
        return vim.tbl_filter(function(sub)
          return vim.startswith(sub, arglead)
        end, doctor.subcommands)
      end,
      desc = 'Beancount: bean-doctor context|linked|region',
    })
    ft.map(buf, 'n', '<leader>d', '<Cmd>BeanDoctor context<CR>', 'Beancount: bean-doctor context')
    ft.map(buf, 'x', '<leader>d', ':BeanDoctor region<CR>', 'Beancount: bean-doctor region')
  end
end
