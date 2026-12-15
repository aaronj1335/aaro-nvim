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

  local function with_dap(fn)
    local ok, dap = pcall(load)
    if not ok then
      return vim.notify('nvim-dap could not be loaded: ' .. tostring(dap), vim.log.levels.ERROR)
    end
    fn(dap)
  end

  local function map(lhs, fn, desc)
    vim.keymap.set('n', lhs, function()
      with_dap(fn)
    end, { buffer = buf, desc = desc })
  end

  -- VS Code's debug keys.
  map('<F5>', function(dap) dap.continue() end, 'Debug: start/continue')
  map('<S-F5>', function(dap) dap.terminate() end, 'Debug: stop')
  map('<F9>', function(dap) dap.toggle_breakpoint() end, 'Debug: toggle breakpoint')
  map('<F10>', function(dap) dap.step_over() end, 'Debug: step over')
  map('<F11>', function(dap) dap.step_into() end, 'Debug: step into')
  map('<S-F11>', function(dap) dap.step_out() end, 'Debug: step out')
  map('<leader>B', function(dap)
    dap.set_breakpoint(vim.fn.input('Breakpoint condition: '))
  end, 'Debug: conditional breakpoint')
  map('<leader>R', function(dap) dap.repl.toggle() end, 'Debug: toggle REPL')

  vim.api.nvim_buf_create_user_command(buf, 'Debug', function(opts)
    local sub = opts.fargs[1] or 'file'
    if not vim.tbl_contains(subcommands, sub) then
      return vim.notify('Debug: expected one of ' .. table.concat(subcommands, ', '), vim.log.levels.ERROR)
    end
    with_dap(function(dap)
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
    end)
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
