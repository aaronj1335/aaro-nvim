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
    vim.list_extend(parts, ctx.classes)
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

local function is_blank(line)
  return line:match('^%s*$') ~= nil
end

local function is_comment(line)
  return line:match('^%s*#') ~= nil
end

local function indent_of(line)
  local ws = line:match('^([ \t]*)')
  local col = 0
  for i = 1, #ws do
    col = col + (ws:byte(i) == 9 and 8 or 1)
  end
  return col
end

local function parse_header(lines, row)
  local line = lines[row]
  local fn = line:match('^%s*async%s+def%s+([%a_][%w_]*)%s*[%[(]')
    or line:match('^%s*def%s+([%a_][%w_]*)%s*[%[(]')
  if fn then
    return { kind = 'def', name = fn }
  end
  local cls = line:match('^%s*class%s+([%a_][%w_]*)%s*[:(%[]')
  if cls then
    local header = line
    local i = row
    while header:find('(', 1, true) and not header:find(')', 1, true) and i < #lines do
      i = i + 1
      header = header .. '\n' .. lines[i]
    end
    return { kind = 'class', name = cls, bases = header:match('(%b())') or '' }
  end
end

-- Tracks triple-quoted strings, bracket depth, and explicit `\` continuations
-- so unindented string bodies and multiline headers don't pop enclosing scopes.
local function advance_lexer(line, state)
  local i, len = 1, #line
  local last_non_ws
  while i <= len do
    if state.triple then
      local ch = line:sub(i, i)
      if ch == '\\' then
        i = i + 2
      elseif line:sub(i, i + 2) == state.triple then
        local q = state.triple:sub(1, 1)
        while line:sub(i + 3, i + 3) == q do
          i = i + 1
        end
        state.triple = nil
        i = i + 3
        last_non_ws = q
      else
        i = i + 1
      end
    else
      local ch = line:sub(i, i)
      if ch == '#' then
        break
      elseif line:sub(i, i + 2) == '"""' or line:sub(i, i + 2) == "'''" then
        state.triple = line:sub(i, i + 2)
        i = i + 3
        last_non_ws = ch
      elseif ch == '"' or ch == "'" then
        local quote = ch
        i = i + 1
        while i <= len do
          local c = line:sub(i, i)
          if c == '\\' then
            i = i + 2
          elseif c == quote then
            i = i + 1
            break
          else
            i = i + 1
          end
        end
        last_non_ws = quote
      else
        if ch == '(' or ch == '[' or ch == '{' then
          state.paren = state.paren + 1
        elseif ch == ')' or ch == ']' or ch == '}' then
          state.paren = math.max(0, state.paren - 1)
        end
        if not ch:match('%s') then
          last_non_ws = ch
        end
        i = i + 1
      end
    end
  end
  state.cont = (state.triple == nil) and (last_non_ws == '\\')
end

local function pop_scopes(scopes, ind)
  while #scopes > 0 and scopes[#scopes].indent >= ind do
    scopes[#scopes] = nil
  end
end

-- Returns `{ classes = { ... }, func = name|nil, target = 'Class::test' }` for
-- the enclosing test function or test class at `row`, or nil outside any test.
function M.test_at_cursor(buf, row)
  buf = buf or 0
  row = row or vim.api.nvim_win_get_cursor(0)[1]
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  if row < 1 or row > #lines then
    return nil
  end

  local state = { triple = nil, paren = 0, cont = false }
  local scopes = {}
  local decorator_indent

  for i = 1, row do
    local line = lines[i]
    local in_cont = state.triple ~= nil or state.paren > 0 or state.cont
    if not in_cont and not is_blank(line) and not is_comment(line) then
      local ind = indent_of(line)
      pop_scopes(scopes, ind)
      if line:match('^%s*@') then
        decorator_indent = ind
      else
        decorator_indent = nil
        local header = parse_header(lines, i)
        if header then
          header.indent = ind
          scopes[#scopes + 1] = header
        end
      end
    elseif i == row and not in_cont then
      -- Blank lines and column-0 comments belong to the next statement's block,
      -- so blank lines between tests don't attach to the preceding test.
      local ind = is_comment(line) and indent_of(line) or 0
      if ind == 0 then
        for j = row + 1, #lines do
          if not is_blank(lines[j]) and not is_comment(lines[j]) then
            ind = indent_of(lines[j])
            break
          end
        end
      end
      pop_scopes(scopes, ind)
    end
    advance_lexer(line, state)
  end

  if decorator_indent then
    for i = row + 1, #lines do
      local line = lines[i]
      local in_cont = state.triple ~= nil or state.paren > 0 or state.cont
      if not in_cont and not is_blank(line) and not is_comment(line) then
        local ind = indent_of(line)
        if ind < decorator_indent then
          break
        elseif ind == decorator_indent then
          local header = parse_header(lines, i)
          if header then
            header.indent = ind
            scopes[#scopes + 1] = header
            break
          elseif not line:match('^%s*@') then
            break
          end
        end
      end
      advance_lexer(line, state)
    end
  end

  local classes = {}
  for _, scope in ipairs(scopes) do
    if scope.kind == 'class' then
      classes[#classes + 1] = scope
    else
      if vim.startswith(scope.name, 'test_') then
        local class_names = vim.tbl_map(function(c)
          return c.name
        end, classes)
        local parts = vim.list_extend(vim.deepcopy(class_names), { scope.name })
        return {
          classes = class_names,
          func = scope.name,
          target = table.concat(parts, '::'),
        }
      end
      break
    end
  end

  local last_class = classes[#classes]
  if last_class and (vim.startswith(last_class.name, 'Test') or last_class.bases:find('TestCase', 1, true)) then
    local class_names = vim.tbl_map(function(c)
      return c.name
    end, classes)
    return {
      classes = class_names,
      func = nil,
      target = table.concat(class_names, '::'),
    }
  end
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
    classes = found.classes,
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
