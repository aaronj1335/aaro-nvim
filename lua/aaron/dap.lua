-- Python debugging with nvim-dap and the project's own debugpy (`uv add --dev
-- debugpy`): buffers whose project environment has it get VS Code's debug keys
-- and :Debug. nvim-dap itself loads the first time you debug.

local project = require('aaron.project')

local M = {}

local subcommands = { 'file', 'test', 'last' }
local file_config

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
  if file_config then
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
  file_config = {
    type = 'python',
    request = 'launch',
    name = 'Python: current file',
    program = '${file}',
    cwd = from_env('root'),
    python = from_env('python'),
    console = 'integratedTerminal',
    justMyCode = false,
  }
  dap.configurations.python = { file_config }
  vim.api.nvim_create_user_command('DebugTerminal', function()
    M.toggle_terminal()
  end, { desc = 'Debug: toggle terminal' })
  return dap
end

-- 'pytest' (default), 'unittest', or a function(ctx) returning a dap config
-- table (merged over the default Python launch config unless request == 'attach').
-- Projects can set this in `.nvim/*.lua`.
M.test_runner = 'pytest'

local test_runners = {
  pytest = function(ctx)
    return {
      name = 'Python: pytest ' .. ctx.target,
      module = 'pytest',
      args = { ctx.file .. '::' .. ctx.target },
    }
  end,
  unittest = function(ctx)
    local parts = {}
    if ctx.module then
      parts[#parts + 1] = ctx.module
    end
    if ctx.func then
      parts[#parts + 1] = ctx.func
    end
    local dotted = table.concat(parts, '.')
    return {
      name = 'Python: unittest ' .. dotted,
      module = 'unittest',
      args = { dotted },
    }
  end,
}

-- Returns `{ func = name, target = name }` for the enclosing `def test_*` at
-- `row` in a `test_*` file, or nil outside any test.
function M.test_at_cursor(buf, row)
  buf = buf or 0
  local name = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ':t')
  if not vim.startswith(name, 'test_') then
    return nil
  end
  row = row or vim.api.nvim_win_get_cursor(0)[1]
  local lines = vim.api.nvim_buf_get_lines(buf, 0, row, false)
  for r = #lines, 1, -1 do
    local line = lines[r]
    if line:match('^%s*async%s+def%s+') or line:match('^%s*def%s+') then
      local fn = line:match('^%s*async%s+def%s+(test_[%w_]+)%s*%(')
        or line:match('^%s*def%s+(test_[%w_]+)%s*%(')
      if fn then
        return { func = fn, target = fn }
      end
      return nil
    end
  end
  return nil
end

function M.run_test(buf, row)
  buf = buf or 0
  row = row or vim.api.nvim_win_get_cursor(0)[1]
  local file = vim.api.nvim_buf_get_name(buf)
  local found = M.test_at_cursor(buf, row)
  if file == '' or not found then
    return vim.notify('No test at cursor', vim.log.levels.WARN)
  end
  local env = project.env(buf)
  if not env then
    return
  end
  local runner = M.test_runner or 'pytest'
  local resolve = type(runner) == 'function' and runner or test_runners[runner]
  if not resolve then
    return vim.notify('Debug: unknown test_runner ' .. vim.inspect(runner), vim.log.levels.ERROR)
  end
  local real_file = vim.uv.fs_realpath(file) or file
  local relpath = vim.fs.relpath(env.root, real_file)
  local mod = relpath and relpath:match('^(.+)%.py$')
  local ctx = {
    file = file,
    relpath = relpath,
    module = mod and mod:gsub('/', '.') or nil,
    func = found.func,
    target = found.target,
    env = env,
    buf = buf,
    row = row,
  }
  local custom = resolve(ctx)
  if not custom then
    return
  end
  local dap = load()
  -- Resolve cwd, python and args now so Debug: rerun last still runs this test
  -- after switching to another file or stepping into a library module.
  local defaults
  if custom.request == 'attach' or (custom.type and custom.type ~= 'python') then
    defaults = {
      type = 'python',
      name = 'Python: test ' .. found.target,
      justMyCode = false,
    }
  else
    defaults = {
      type = 'python',
      request = 'launch',
      name = 'Python: test ' .. found.target,
      cwd = env.root,
      python = env.python,
      console = 'integratedTerminal',
      justMyCode = false,
    }
  end
  dap.run(vim.tbl_extend('force', defaults, custom))
end

function M.run_last()
  if not package.loaded.dap then
    return vim.notify('No configuration available to re-run', vim.log.levels.INFO)
  end
  require('dap').run_last()
end

local function terminal_buffers()
  local session_names = {}
  local seen = {}
  local dap = package.loaded.dap
  if dap and dap.sessions then
    for _, s in pairs(dap.sessions()) do
      if s.term_buf and vim.api.nvim_buf_is_valid(s.term_buf) then
        seen[s.term_buf] = true
        session_names[s.term_buf] = s.config and s.config.name
      end
    end
  end
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].buftype == 'terminal' then
      local name = vim.api.nvim_buf_get_name(buf)
      if name:find('dap-terminal', 1, true) then
        seen[buf] = true
      end
    end
  end
  local bufs = vim.tbl_keys(seen)
  table.sort(bufs)
  return bufs, session_names
end

local function toggle_terminal_buf(buf)
  local tab_wins = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_buf(win) == buf then
      tab_wins[#tab_wins + 1] = win
    end
  end
  if #tab_wins > 0 then
    for _, win in ipairs(tab_wins) do
      pcall(vim.api.nvim_win_close, win, false)
    end
  else
    vim.cmd('botright sbuffer ' .. buf)
  end
end

function M.toggle_terminal()
  if not package.loaded.dap then
    return vim.notify('No DAP terminal', vim.log.levels.INFO)
  end
  local bufs, session_names = terminal_buffers()
  if #bufs == 0 then
    return vim.notify('No DAP terminal', vim.log.levels.INFO)
  elseif #bufs == 1 then
    return toggle_terminal_buf(bufs[1])
  end
  local tab_visible = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    tab_visible[vim.api.nvim_win_get_buf(win)] = true
  end
  local items = vim.tbl_map(function(buf)
    local name = vim.api.nvim_buf_get_name(buf)
    local label = session_names[buf] or (name ~= '' and vim.fn.fnamemodify(name, ':t') or '[dap-terminal]')
    return { buf = buf, label = label, visible = tab_visible[buf] == true }
  end, bufs)
  vim.ui.select(items, {
    prompt = 'DAP terminal:',
    format_item = function(item)
      return ('%d: %s%s'):format(item.buf, item.label, item.visible and ' (visible)' or '')
    end,
  }, function(choice)
    if choice then
      toggle_terminal_buf(choice.buf)
    end
  end)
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
    dap.run(vim.deepcopy(file_config))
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
    desc = 'Debug: Python file|test|last (project debugpy)',
  })
end

return M
