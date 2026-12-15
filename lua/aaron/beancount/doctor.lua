-- :BeanDoctor [context|linked|region]: run the project's bean-doctor on the
-- transaction at the cursor (or the selected lines, for region) and show the
-- output in a scratch tab, like the VS Code extension's "doctor" command.

local project = require('aaron.project')

local M = {}

M.subcommands = { 'context', 'linked', 'region' }

-- Scratch buffers by name, reused when the same report is rerun.
local scratch = {}

local function show(name, lines)
  local buf = scratch[name]
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = 'wipe'
    pcall(vim.api.nvim_buf_set_name, buf, name)
    scratch[name] = buf
  end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  local win = vim.fn.bufwinid(buf)
  if win ~= -1 then
    vim.api.nvim_set_current_win(win)
  else
    vim.cmd('tab sbuffer ' .. buf)
  end
end

-- `opts` are the command's: args, line1, line2.
function M.run(opts)
  local sub = opts.args ~= '' and opts.args or 'context'
  if not vim.tbl_contains(M.subcommands, sub) then
    return vim.notify(('BeanDoctor: unknown subcommand %q'):format(sub), vim.log.levels.ERROR)
  end
  local env = project.env(0)
  local exe = project.exe(env, 'bean-doctor')
  if not exe then
    return vim.notify('BeanDoctor: bean-doctor is not installed in this project', vim.log.levels.ERROR)
  end
  vim.cmd('silent update')
  local file = vim.api.nvim_buf_get_name(0)
  local lines = sub == 'region' and { opts.line1, opts.line2 } or { opts.line1 }
  local name = ('%s.%s.%s.beancount'):format(vim.fn.fnamemodify(file, ':t:r'), sub, table.concat(lines, '-'))
  vim.system(
    { exe, sub, require('aaron.beancount').main_file(env.root, file), file .. ':' .. table.concat(lines, ':') },
    { text = true, cwd = env.root, env = project.process_env(env) },
    vim.schedule_wrap(function(res)
      if res.code ~= 0 then
        local msg = vim.trim((res.stderr or '') ~= '' and res.stderr or res.stdout or '')
        return vim.notify(('bean-doctor %s failed:\n%s'):format(sub, msg), vim.log.levels.ERROR)
      end
      show(name, vim.split(res.stdout or '', '\n', { trimempty = true }))
    end)
  )
end

return M
