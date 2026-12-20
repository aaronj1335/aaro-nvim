local buf = vim.api.nvim_get_current_buf()
local outline = require('aaron.beancount.outline')
local project = require('aaron.project')

vim.bo.commentstring = '; %s'
vim.opt_local.foldmethod = 'expr'
vim.opt_local.foldexpr = outline.foldexpr
vim.opt_local.foldlevel = 99

vim.keymap.set('n', 'gO', outline.open_sidebar, { buf = buf, desc = 'Beancount: outline sidebar' })

-- Cleared per buffer: :e, and reloading after an outside change, run this file again.
local group = vim.api.nvim_create_augroup('aaron.beancount', { clear = false })
vim.api.nvim_clear_autocmds({ group = group, buf = buf })
vim.api.nvim_create_autocmd({ 'BufWritePost', 'BufWinEnter' }, {
  group = group,
  buf = buf,
  desc = 'Refresh the beancount outline sidebar',
  callback = function()
    outline.refresh_sidebars(buf)
  end,
})

local env = project.env(buf)
if project.exe(env, 'bean-check') then
  vim.api.nvim_buf_create_user_command(buf, 'BeanCalc', function()
    require('aaron.beancount.calc').run()
  end, { desc = 'Beancount: calculate line, copy result' })
  vim.keymap.set('n', '<localleader>c', '<Cmd>BeanCalc<CR>', {
    buf = buf,
    desc = 'Beancount: calculate line, copy result',
  })

  if project.exe(env, 'bean-doctor') then
    local doctor = require('aaron.beancount.doctor')
    vim.api.nvim_buf_create_user_command(buf, 'BeanDoctor', doctor.run, {
      nargs = '?',
      range = true,
      complete = function(arglead)
        return vim.tbl_filter(function(sub)
          return vim.startswith(sub, arglead)
        end, doctor.subcommands)
      end,
      desc = 'Beancount: bean-doctor context|linked|region',
    })
    vim.keymap.set('n', '<localleader>d', '<Cmd>BeanDoctor context<CR>', {
      buf = buf,
      desc = 'Beancount: bean-doctor context',
    })
    vim.keymap.set(
      'x',
      '<localleader>d',
      ':BeanDoctor region<CR>',
      { buf = buf, desc = 'Beancount: bean-doctor region' }
    )
  end
end
