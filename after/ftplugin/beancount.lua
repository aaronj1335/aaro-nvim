local buf = vim.api.nvim_get_current_buf()
local outline = require('aaron.beancount.outline')
local project = require('aaron.project')

vim.bo.commentstring = '; %s'
vim.opt_local.foldmethod = 'expr'
vim.opt_local.foldexpr = "v:lua.require'aaron.beancount.outline'.foldexpr()"
vim.opt_local.foldlevel = 99

local function map(mode, lhs, rhs, desc)
  vim.keymap.set(mode, lhs, rhs, { buffer = buf, desc = desc })
end

map('n', 'gO', outline.open_sidebar, 'Beancount: outline sidebar')

-- In a group this file clears: :e, and reloading after an outside change,
-- run it again.
vim.api.nvim_create_autocmd({ 'BufWritePost', 'BufWinEnter' }, {
  group = vim.api.nvim_create_augroup('aaron.beancount.' .. buf, {}),
  buffer = buf,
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
  map('n', '<leader>c', '<Cmd>BeanCalc<CR>', 'Beancount: calculate line, copy result')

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
    map('n', '<leader>d', '<Cmd>BeanDoctor context<CR>', 'Beancount: bean-doctor context')
    map('x', '<leader>d', ':BeanDoctor region<CR>', 'Beancount: bean-doctor region')
  end
end
