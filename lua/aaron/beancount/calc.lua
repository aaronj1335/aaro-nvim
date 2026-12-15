-- :BeanCalc: evaluate the current line with python/beancalc.py (run by the
-- project's Python), rewrite it as `<line> = <result>` and copy the result,
-- like the VS Code extension's "calc" command.

local M = {}

function M.run()
  local env = require('aaron.project').env(0)
  if not env then
    return vim.notify('BeanCalc: no project environment', vim.log.levels.ERROR)
  end
  local script = vim.api.nvim_get_runtime_file('python/beancalc.py', false)[1]
  local res = vim
    .system({ env.python, '-I', script }, { stdin = vim.api.nvim_get_current_line() .. '\n', text = true })
    :wait(10000)
  if res.code ~= 0 then
    local msg = vim.trim(res.stderr or '')
    return vim.notify(msg ~= '' and msg or 'BeanCalc failed', vim.log.levels.ERROR)
  end
  local ok, out = pcall(vim.json.decode, res.stdout)
  if not ok or type(out) ~= 'table' or type(out.line) ~= 'string' then
    return vim.notify('BeanCalc: unexpected output: ' .. (res.stdout or ''), vim.log.levels.ERROR)
  end
  vim.api.nvim_set_current_line(out.line)
  local reg = vim.fn.has('clipboard') == 1 and '+' or '"'
  vim.fn.setreg(reg, out.result)
  local where = reg == '+' and 'the clipboard' or 'register "'
  vim.api.nvim_echo({ { ('%s copied to %s'):format(out.result, where) } }, false, {})
end

return M
