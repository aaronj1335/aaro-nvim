-- Python debugging with nvim-dap and the project's own debugpy (`uv add --dev
-- debugpy`): buffers whose project environment has it get VS Code's debug keys
-- and :Debug. nvim-dap itself loads the first time you debug.

local project = require('aaron.project')

local M = {}

-- In the order nvim-dap lists their configurations.
local config_names = { 'file', 'pytest', 'attach' }
local subcommands = { 'file', 'pytest', 'test', 'attach', 'last' }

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
  end, config_names)
  return dap
end

local function is_blank(line)
  return line:match('^%s*$') ~= nil
end

local function indent_of(line)
  local ws = line:match('^([ \t]*)')
  local col = 0
  for i = 1, #ws do
    col = col + (ws:byte(i) == 9 and 8 or 1)
  end
  return col
end

local function parse_header(line)
  local fn = line:match('^%s*async%s+def%s+([%a_][%w_]*)%s*%(')
    or line:match('^%s*def%s+([%a_][%w_]*)%s*%(')
  if fn then
    return { kind = 'def', name = fn }
  end
  local cls, bases = line:match('^%s*class%s+([%a_][%w_]*)%s*(%b())%s*:')
  if not cls then
    cls = line:match('^%s*class%s+([%a_][%w_]*)%s*[:(]')
  end
  if cls then
    return { kind = 'class', name = cls, bases = bases or '' }
  end
end

local function decorated_target(lines, row)
  local ind = indent_of(lines[row])
  for i = row + 1, #lines do
    local line = lines[i]
    if not is_blank(line) and not line:match('^%s*#') then
      local line_ind = indent_of(line)
      if line_ind < ind then
        return nil
      elseif line_ind == ind then
        if parse_header(line) then
          return i
        elseif not line:match('^%s*@') and not line:match('^%s*%)') then
          return nil
        end
      end
    end
  end
end

-- Returns the pytest node target under the cursor (e.g. `TestMath::test_add`
-- or `test_add`), or nil outside any test function or test class.
function M.test_at_cursor(buf, row)
  buf = buf or 0
  row = row or vim.api.nvim_win_get_cursor(0)[1]
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  if row < 1 or row > #lines then
    return nil
  end

  if lines[row]:match('^%s*@') then
    row = decorated_target(lines, row) or row
  end

  local cur_indent = 0
  if not is_blank(lines[row]) then
    cur_indent = indent_of(lines[row])
  else
    -- A blank line belongs to the next non-blank block, so blank lines between
    -- top-level tests don't attach to the preceding test.
    for i = row + 1, #lines do
      if not is_blank(lines[i]) then
        cur_indent = indent_of(lines[i])
        break
      end
    end
  end

  local scopes = {}
  local cur_header = parse_header(lines[row])
  if cur_header then
    scopes[#scopes + 1] = cur_header
  end

  local limit = cur_indent
  for i = row - 1, 1, -1 do
    if limit == 0 then
      break
    end
    local line = lines[i]
    if not is_blank(line) and not line:match('^%s*#') then
      local ind = indent_of(line)
      if ind < limit then
        limit = ind
        local header = parse_header(line)
        if header then
          scopes[#scopes + 1] = header
        end
      end
    end
  end

  local classes = {}
  for i = #scopes, 1, -1 do
    local scope = scopes[i]
    if scope.kind == 'class' then
      classes[#classes + 1] = scope
    else
      if vim.startswith(scope.name, 'test_') then
        local parts = vim.tbl_map(function(c)
          return c.name
        end, classes)
        parts[#parts + 1] = scope.name
        return table.concat(parts, '::')
      end
      break
    end
  end

  local last_class = classes[#classes]
  if last_class and (vim.startswith(last_class.name, 'Test') or last_class.bases:find('TestCase', 1, true)) then
    return table.concat(
      vim.tbl_map(function(c)
        return c.name
      end, classes),
      '::'
    )
  end
end

function M.run_test(buf, row)
  buf = buf or 0
  local file = vim.api.nvim_buf_get_name(buf)
  local target = M.test_at_cursor(buf, row)
  if file == '' or not target then
    return vim.notify('No test at cursor', vim.log.levels.WARN)
  end
  local env = project.env(buf)
  if not env then
    return
  end
  local dap = load()
  -- Resolve cwd, python and args now so Debug: rerun last still runs this test
  -- after switching to another file or stepping into a library module.
  local config = vim.tbl_extend('force', configs.pytest, {
    name = 'Python: pytest ' .. target,
    cwd = env.root,
    python = env.python,
    args = { file .. '::' .. target },
  })
  dap.run(config)
end

function M.run_last()
  if not package.loaded.dap then
    return vim.notify('No configuration available to re-run', vim.log.levels.INFO)
  end
  require('dap').run_last()
end

function M.setup_buffer(buf)
  if not project.has_module(project.env(buf), 'debugpy') then
    return
  end

  -- VS Code's debug keys.
  vim.keymap.set('n', '<F5>', function() load().continue() end, { buf = buf, desc = 'Debug: start/continue' })
  vim.keymap.set('n', '<S-F5>', function() load().terminate() end, { buf = buf, desc = 'Debug: stop' })
  vim.keymap.set('n', '<F9>', function()
    load().toggle_breakpoint()
  end, { buf = buf, desc = 'Debug: toggle breakpoint' })
  vim.keymap.set('n', '<F10>', function() load().step_over() end, { buf = buf, desc = 'Debug: step over' })
  vim.keymap.set('n', '<F11>', function() load().step_into() end, { buf = buf, desc = 'Debug: step into' })
  vim.keymap.set('n', '<S-F11>', function() load().step_out() end, { buf = buf, desc = 'Debug: step out' })
  vim.keymap.set('n', '<leader>B', function()
    load().set_breakpoint(vim.fn.input('Breakpoint condition: '))
  end, { buf = buf, desc = 'Debug: conditional breakpoint' })
  vim.keymap.set('n', '<leader>R', function() load().repl.toggle() end, { buf = buf, desc = 'Debug: toggle REPL' })

  vim.api.nvim_buf_create_user_command(buf, 'DebugTest', function()
    M.run_test()
  end, { desc = 'Debug: test at cursor' })
  vim.api.nvim_buf_create_user_command(buf, 'DebugLast', function()
    M.run_last()
  end, { desc = 'Debug: rerun last' })

  vim.api.nvim_buf_create_user_command(buf, 'Debug', function(opts)
    local sub = opts.fargs[1] or 'file'
    if not vim.tbl_contains(subcommands, sub) then
      return vim.notify('Debug: expected one of ' .. table.concat(subcommands, ', '), vim.log.levels.ERROR)
    end
    if sub == 'test' then
      return M.run_test()
    elseif sub == 'last' then
      return M.run_last()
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
    desc = 'Debug: Python file|pytest|test|attach [host:]port|last (project debugpy)',
  })
end

return M
