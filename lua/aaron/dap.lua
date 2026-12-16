-- Python debugging with nvim-dap and the project's own debugpy (`uv add --dev
-- debugpy`): buffers whose project environment has it get VS Code's debug keys
-- and :Debug. nvim-dap itself loads the first time you debug.

local project = require('aaron.project')

local M = {}

-- In the order nvim-dap lists their configurations.
local subcommands = { 'file', 'pytest', 'attach' }

-- By subcommand, once nvim-dap is loaded.
local configs

-- `-I` keeps the working directory and $PYTHON* variables off the adapter's
-- import path, so only the venv's own debugpy can run.
function M.adapter(callback, config)
  if config.request == 'attach' then
    local connect = config.connect or {}
    return callback({
      type = 'server',
      host = connect.host or '127.0.0.1',
      port = assert(tonumber(connect.port), 'attach needs connect.port'),
      options = { source_filetype = 'python' },
    })
  end
  callback({
    type = 'executable',
    command = assert(config.python, 'no project Python'),
    args = { '-I', '-m', 'debugpy.adapter' },
    options = { source_filetype = 'python' },
  })
end

local function load()
  if not package.loaded.dap then
    vim.cmd.packadd('nvim-dap')
  end
  local dap = require('dap')
  if configs then
    return dap
  end
  dap.adapters.python = M.adapter
  local function from_env(field)
    return function()
      local env = project.env(0)
      return env and env[field] or dap.ABORT
    end
  end
  -- justMyCode mirrors "debugpy.debugJustMyCode": false in VS Code.
  local launch = {
    type = 'python',
    request = 'launch',
    cwd = from_env('root'),
    python = from_env('python'),
    console = 'integratedTerminal',
    justMyCode = false,
  }
  configs = {
    file = vim.tbl_extend('force', launch, { name = 'Python: current file', program = '${file}' }),
    pytest = vim.tbl_extend('force', launch, {
      name = 'Python: pytest current file',
      module = 'pytest',
      args = { '${file}' },
    }),
    attach = {
      type = 'python',
      request = 'attach',
      name = 'Python: attach to debugpy on localhost:5678',
      connect = { host = '127.0.0.1', port = 5678 },
      justMyCode = false,
    },
  }
  dap.configurations.python = vim.tbl_map(function(sub)
    return configs[sub]
  end, subcommands)
  return dap
end

function M.setup_buffer(buf)
  if not project.has_module(project.env(buf), 'debugpy') then
    return
  end

  -- VS Code's debug keys.
  vim.keymap.set('n', '<F5>', function() load().continue() end, { buffer = buf, desc = 'Debug: start/continue' })
  vim.keymap.set('n', '<S-F5>', function() load().terminate() end, { buffer = buf, desc = 'Debug: stop' })
  vim.keymap.set('n', '<F9>', function()
    load().toggle_breakpoint()
  end, { buffer = buf, desc = 'Debug: toggle breakpoint' })
  vim.keymap.set('n', '<F10>', function() load().step_over() end, { buffer = buf, desc = 'Debug: step over' })
  vim.keymap.set('n', '<F11>', function() load().step_into() end, { buffer = buf, desc = 'Debug: step into' })
  vim.keymap.set('n', '<S-F11>', function() load().step_out() end, { buffer = buf, desc = 'Debug: step out' })
  vim.keymap.set('n', '<leader>B', function()
    load().set_breakpoint(vim.fn.input('Breakpoint condition: '))
  end, { buffer = buf, desc = 'Debug: conditional breakpoint' })
  vim.keymap.set('n', '<leader>R', function() load().repl.toggle() end, { buffer = buf, desc = 'Debug: toggle REPL' })

  vim.api.nvim_buf_create_user_command(buf, 'Debug', function(opts)
    local sub = opts.fargs[1] or 'file'
    if not vim.tbl_contains(subcommands, sub) then
      return vim.notify('Debug: expected one of ' .. table.concat(subcommands, ', '), vim.log.levels.ERROR)
    end
    local dap = load()
    local config = vim.deepcopy(configs[sub])
    if sub == 'attach' and opts.fargs[2] then
      local host, port = opts.fargs[2]:match('^(.-):?(%d+)$')
      if not port then
        return vim.notify('Debug attach: expected [host:]port', vim.log.levels.ERROR)
      end
      config.connect = { host = host ~= '' and host or '127.0.0.1', port = tonumber(port) }
      config.name = ('Python: attach to debugpy on %s:%s'):format(config.connect.host, port)
    end
    dap.run(config)
  end, {
    nargs = '*',
    complete = function(arglead, line)
      if #vim.split(line, '%s+') > 2 then
        return {}
      end
      return vim.tbl_filter(function(sub)
        return vim.startswith(sub, arglead)
      end, subcommands)
    end,
    desc = 'Debug: Python file|pytest|attach [host:]port (project debugpy)',
  })
end

return M
