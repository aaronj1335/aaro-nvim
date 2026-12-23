-- Headless checks for this config. Run them with tests/run.sh, which uses
-- throwaway XDG directories (the config dir is a symlink to this repo) and
-- runs:  nvim -u init.lua -l tests/spec.lua
--
-- Without extra setup these use stub tools in temporary projects (a real but
-- empty virtualenv plus shell-script stand-ins for bean-check/bean-doctor/…),
-- so nothing gets installed. Set TEST_TOOLS_VENV to a virtualenv that has
-- beancount, beancount-lsp and debugpy (tests/run.sh --with-tools creates one
-- in the temp directory) to also exercise the real language server and
-- debugger.

local script = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p')
local repo = vim.fs.dirname(vim.fs.dirname(script))
local fixtures = vim.fs.joinpath(repo, 'tests', 'fixtures')
local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, 'p')
-- tests/run.sh keeps its config directory between runs.
local allowlist = require('aaron.trust').allowlist_file()
vim.fn.delete(allowlist)

local passed, failed, skipped = 0, 0, 0

local function reset()
  pcall(vim.cmd, 'silent! tabonly!')
  pcall(vim.cmd, 'silent! only!')
  pcall(vim.cmd, 'silent! lclose')
  vim.cmd('silent! enew!')
end

local function test(name, fn)
  reset()
  local ok, err = xpcall(fn, debug.traceback)
  if ok then
    passed = passed + 1
    print('ok    ' .. name)
  else
    failed = failed + 1
    print('FAIL  ' .. name .. '\n' .. tostring(err))
  end
end

local function skip(name, why)
  skipped = skipped + 1
  print(('skip  %s (%s)'):format(name, why))
end

local function eq(expected, actual, what)
  if not vim.deep_equal(expected, actual) then
    error(
      ('%s\n  expected: %s\n  actual:   %s'):format(what or 'values differ', vim.inspect(expected), vim.inspect(actual)),
      2
    )
  end
end

local function ok(value, what)
  if not value then
    error(what or 'expected a true value', 2)
  end
end

local function wait_for(cond, ms, what)
  if not vim.wait(ms or 5000, cond, 20) then
    error('timed out waiting for ' .. (what or 'condition'), 2)
  end
end

--- A temporary project with the fixtures and a `.git` (the project boundary).
local function project(name)
  local dir = vim.fs.joinpath(tmp, name)
  vim.fn.mkdir(dir .. '/.git', 'p')
  for _, f in ipairs({ 'main.beancount', 'broken.beancount', 'notes.md' }) do
    vim.fn.writefile(vim.fn.readfile(vim.fs.joinpath(fixtures, f)), vim.fs.joinpath(dir, f))
  end
  return dir
end

--- Add `dir` to trusted_directories.txt.
local function trust(dir)
  vim.fn.writefile({ dir }, allowlist, 'a')
end

--- An empty virtualenv in `dir/.venv` plus stub executables in its bin/.
--- `dir` is trusted unless `opts.untrusted`.
local function venv(dir, stubs, opts)
  local path = dir .. '/.venv'
  local res = vim.system({ 'python3', '-m', 'venv', '--without-pip', path }):wait()
  assert(res.code == 0, res.stderr)
  -- Don't depend on the runner's umask: group/world-writable venvs are refused.
  assert(vim.uv.fs_chmod(path, tonumber('755', 8)))
  assert(vim.uv.fs_chmod(path .. '/bin', tonumber('755', 8)))
  assert(vim.uv.fs_chmod(path .. '/pyvenv.cfg', tonumber('644', 8)))
  if not (opts and opts.untrusted) then
    trust(dir)
  end
  for exe, body in pairs(stubs or {}) do
    local file = path .. '/bin/' .. exe
    vim.fn.writefile({ '#!/bin/sh', body }, file)
    assert(vim.uv.fs_chmod(file, tonumber('755', 8)))
  end
  return path
end

local function site_packages(venv_path)
  return assert(vim.fn.glob(venv_path .. '/lib/python*/site-packages', true, true)[1])
end

local function titles(buf)
  local out = {}
  for _, item in ipairs(require('aaron.palette').items(buf)) do
    out[item.title] = item.key or ''
  end
  return out
end

--- Run fn with vim.notify captured; returns the notices.
local function capture_notices(fn)
  local notices, orig = {}, vim.notify
  vim.notify = function(msg, level)
    notices[#notices + 1] = { msg = msg, level = level }
  end
  local okay, err = pcall(fn, notices)
  vim.notify = orig
  assert(okay, err)
  return notices
end

local K = vim.lsp.protocol.SymbolKind

-- Startup ----------------------------------------------------------------------

test('startup: no errors, plugins installed at the locked revisions', function()
  eq('', vim.v.errmsg, 'v:errmsg after startup')
  eq('g', vim.g.mapleader)
  eq('nordfox', vim.g.colors_name)

  local lock = vim.json.decode(table.concat(vim.fn.readfile(repo .. '/nvim-pack-lock.json'), '\n'))
  local installed = {}
  for _, p in ipairs(vim.pack.get(nil, { info = false })) do
    installed[p.spec.name] = p
  end
  for name, data in pairs(lock.plugins) do
    ok(installed[name], name .. ' is not installed')
    eq(data.rev, installed[name].rev, name .. ' revision')
    ok(installed[name].active, name .. ' is not active')
  end
  ok(vim.fn.exists(':DapContinue') == 0, 'nvim-dap is loaded at startup')
end)

test('startup: minimum Neovim version comes from editor-versions.env', function()
  local dir = vim.fs.joinpath(tmp, 'min-version')
  vim.fs.mkdir(dir, { parents = true })
  vim.fn.writefile(vim.fn.readfile(repo .. '/init.lua'), dir .. '/init.lua')
  vim.fn.writefile({ 'NVIM_VERSION=99.0.1' }, dir .. '/editor-versions.env')
  local res = vim
    .system({
      vim.v.progpath,
      '--headless',
      '-u',
      dir .. '/init.lua',
      '-c',
      'lua io.stdout:write(tostring(vim.g.mapleader))',
      '-c',
      'qa!',
    }, { text = true })
    :wait(30000)
  ok(res.stderr:find('This config needs Neovim 99.0 or newer.', 1, true), res.stderr)
  eq('nil', res.stdout, 'init.lua returned early')
end)

test('plugin update check: headless startup neither checks nor prompts', function()
  ok(not vim.uv.fs_stat(require('aaron.pack_check').stamp_file()), 'stamp written without a UI')
end)

test('plugin update check: monthly, prompts only when a remote moved', function()
  local check = require('aaron.pack_check')
  local stamp = tmp .. '/pack-check/stamp'
  local plugins = {
    { spec = { name = 'a', src = 'https://x/a' }, rev = 'aaa' },
    { spec = { name = 'b', src = 'https://x/b' }, rev = 'bbb' },
    { spec = { name = 'pinned', src = 'https://x/p', version = 'v1' }, rev = 'ppp' },
  }
  local asked, updated, queried
  local function run(now, heads, answer)
    asked, updated, queried = nil, nil, nil
    return check.run({
      now = now,
      stamp = stamp,
      plugins = plugins,
      remote_heads = function(srcs)
        queried = srcs
        return heads
      end,
      confirm = function(names)
        asked = names
        return answer
      end,
      update = function(names)
        updated = names
      end,
    })
  end

  -- No network: nothing recorded, so the next start tries again.
  eq(nil, run(1000, {}, true))
  eq({ 'https://x/a', 'https://x/b' }, queried, 'pinned plugins are not queried')
  ok(not vim.uv.fs_stat(stamp), 'stamp written without network')

  -- Up to date: no prompt, but the month starts.
  eq({}, run(1000, { ['https://x/a'] = 'aaa', ['https://x/b'] = 'bbb' }, true))
  eq(nil, asked)
  eq(nil, run(1000 + check.interval - 1, { ['https://x/a'] = 'new' }, true))
  eq(nil, queried, 'checked again within a month')

  -- A month later b moved: asked, and No continues without updating.
  local later = 1000 + check.interval
  eq({ 'b' }, run(later, { ['https://x/a'] = 'aaa', ['https://x/b'] = 'new' }, false))
  eq({ 'b' }, asked)
  eq(nil, updated)
  eq(nil, run(later + 1, { ['https://x/b'] = 'new' }, true), 'asked again right after No')

  -- Yes opens vim.pack.update for just those plugins.
  eq({ 'a', 'b' }, run(later + check.interval, { ['https://x/a'] = 'n1', ['https://x/b'] = 'n2' }, true))
  eq({ 'a', 'b' }, updated)
end)

test('plugin update check: reads HEAD with git ls-remote; bad remotes are missing', function()
  local origin = tmp .. '/pack-check-origin'
  vim.fn.mkdir(origin, 'p')
  local function git(...)
    local res = vim.system({ 'git', '-C', origin, ... }, { text = true }):wait()
    eq(0, res.code, table.concat({ ... }, ' ') .. ': ' .. res.stderr)
    return vim.trim(res.stdout)
  end
  git('init', '-q')
  git('-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-q', '--allow-empty', '-m', 'x')
  local head = git('rev-parse', 'HEAD')
  local missing = tmp .. '/pack-check-missing'
  eq({ [origin] = head }, require('aaron.pack_check').remote_heads({ origin, missing }, 5000))
end)

test('options carried over from vimrc and VS Code', function()
  ok(vim.o.ignorecase and vim.o.smartcase, 'ignorecase/smartcase')
  eq({ true, 2, 3 }, { vim.o.expandtab, vim.o.shiftwidth, vim.o.scrolloff })
  ok(vim.o.undofile and not vim.o.equalalways and not vim.o.number, 'undofile/noequalalways/nonumber')
  eq('tab:▸ ,trail:·', vim.o.listchars)
  ok(vim.o.list and not vim.o.modeline and not vim.o.exrc, 'list/nomodeline/noexrc')
  eq('ver:1,hor:2', vim.o.mousescroll)
end)

test('completion: markdown stays opted out across insert mode', function()
  local dir = project('md-ac')
  vim.cmd.edit(dir .. '/notes.md')
  eq(false, vim.bo.autocomplete)
  vim.api.nvim_exec_autocmds('InsertEnter', { buf = 0 })
  vim.api.nvim_exec_autocmds('InsertLeave', { buf = 0 })
  eq(false, vim.bo.autocomplete)
end)

test('completion: automatic LSP source ignores whitespace, punctuation and bare numbers', function()
  local completion = require('aaron.completion')
  local orig_info, orig_omni = vim.fn.complete_info, vim.lsp.omnifunc
  local calls = 0
  vim.lsp.omnifunc = function()
    calls = calls + 1
    return -2
  end
  local auto_flag = 1
  vim.fn.complete_info = function()
    return { auto = auto_flag }
  end
  local okay, err = pcall(function()
    local function check(line)
      -- Normal-mode cursor clamps to #line - 1; a trailing space keeps col == #line.
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { line .. ' ' })
      vim.api.nvim_win_set_cursor(0, { 1, #line })
      return completion.lsp(1, '')
    end
    for _, line in ipairs({ '', '    ', 'def f():', 'print(x)', 'x = ', 'x = 123', 'os.' }) do
      eq(-3, check(line), 'auto skips ' .. vim.inspect(line))
    end
    eq(0, calls)
    for _, line in ipairs({ '    p', '    foo_1', 'os.pa' }) do
      eq(-2, check(line), 'auto queries ' .. vim.inspect(line))
    end
    eq(3, calls)
    auto_flag = 0
    eq(-2, check('    '), 'manual <C-n> still queries on whitespace')
    eq(4, calls)
  end)
  vim.fn.complete_info, vim.lsp.omnifunc = orig_info, orig_omni
  assert(okay, err)
end)

test('keymaps: Cmd-P, Cmd-Shift-P, Cmd-Shift-O, Cmd-/ and leader fallbacks', function()
  for lhs, desc in pairs({
    ['<D-p>'] = 'Quick open',
    ['<leader>p'] = 'Quick open',
    ['<D-S-p>'] = 'Command palette',
    ['<D-P>'] = 'Command palette',
    ['<leader>P'] = 'Command palette',
    ['<D-S-o>'] = 'Go to symbol in buffer',
    ['<D-O>'] = 'Go to symbol in buffer',
    ['<leader>o'] = 'Go to symbol in buffer',
    ['<leader>e'] = 'Toggle file tree',
    ['<leader>h'] = 'Show diagnostics under the cursor',
    gd = 'Go to definition',
    gt = 'Next editor tab',
    gT = 'Previous editor tab',
    ['g<'] = 'Move editor tab left',
    ['g>'] = 'Move editor tab right',
    ['<leader>w'] = 'Close editor tab',
  }) do
    eq(desc, vim.fn.maparg(lhs, 'n', false, true).desc, lhs)
  end
  eq(vim.keycode('<C-r>'), vim.keycode(vim.fn.maparg('U', 'n')), 'U')
  eq(vim.keycode('<C-^>'), vim.keycode(vim.fn.maparg('<leader>b', 'n')), '<leader>b')
  eq('gj', vim.fn.maparg('j', 'n'))
  for _, lhs in ipairs({ '<leader>y', ',y' }) do
    eq('"+yy', vim.fn.maparg(lhs, 'n'), lhs)
    eq('"+y', vim.fn.maparg(lhs, 'x'), lhs)
  end
  for _, mode in ipairs({ 'n', 'x', 'i' }) do
    eq('Toggle comment', vim.fn.maparg('<D-/>', mode, false, true).desc, '<D-/> ' .. mode)
  end
  for _, mode in ipairs({ 'i', 'c' }) do
    eq(vim.keycode('<C-w>'), vim.keycode(vim.fn.maparg('<M-BS>', mode)), '<M-BS> ' .. mode)
  end
end)

test('quick open: fzf-lua with fzf, a notice without it', function()
  local qo = require('aaron.quickopen')
  if vim.fn.executable('fzf') == 1 then
    ok(qo.has_fzf(), 'fzf-lua is used when fzf is installed')
    ok(require('fzf-lua.providers.ui_select').is_registered(), 'fzf-lua is the vim.ui.select UI')
    local config = require('fzf-lua.config').globals
    for _, picker in ipairs({ 'files', 'global' }) do
      -- So caches that ignore themselves stay hidden outside a git repo too.
      ok(config[picker].rg_opts:find('--no-require-git', 1, true), picker .. ' rg_opts')
      ok(config[picker].fd_opts:find('--no-require-git', 1, true), picker .. ' fd_opts')
      eq(nil, config[picker].formatter, picker .. ' keeps plain paths')
    end
  end
  local has = qo.has_fzf
  qo.has_fzf = function()
    return false
  end
  local notices = capture_notices(qo.open)
  qo.has_fzf = has
  eq(vim.log.levels.ERROR, notices[1].level, 'Quick Open without fzf says so')
end)

test('quick open: recently opened files come first', function()
  local qo = require('aaron.quickopen')
  vim.cmd('edit ' .. fixtures .. '/notes.md')
  vim.cmd('edit tests/fixtures/main.beancount')
  vim.fn.writefile({}, vim.fs.joinpath(tmp, 'outside.txt'))
  vim.cmd.edit(vim.fs.joinpath(tmp, 'outside.txt'))
  eq({ 'tests/fixtures/main.beancount', 'tests/fixtures/notes.md' }, vim.list_slice(qo.recent(), 1, 2))

  if not qo.has_fzf() then
    return
  end
  -- fzf scores `init.lua` and lua/aaron/beancount/init.lua the same (`init`
  -- starts the file name) and would list the shorter first.
  vim.cmd('silent! %bwipeout!')
  vim.cmd('edit lua/aaron/beancount/init.lua')
  -- What fzf-lua runs for Quick Open with rg, and how fzf ranks it.
  local fzf = package.loaded['fzf-lua']
  package.loaded['fzf-lua'] = { global = function() end }
  local okay, err = pcall(qo.open)
  package.loaded['fzf-lua'] = fzf
  assert(okay, err)
  local opts = require('fzf-lua.config').globals.global
  local list = vim.system({ 'sh', '-c', 'rg ' .. opts.rg_opts }, { text = true }):wait()
  eq(0, list.code, list.stderr)
  local lines = vim.split(list.stdout, '\n', { trimempty = true })
  eq('lua/aaron/beancount/init.lua', lines[1])
  eq(1, #vim.tbl_filter(function(l)
    return l == 'lua/aaron/beancount/init.lua'
  end, lines), 'listed once')
  local ranked = vim
    .system({ 'fzf', '--scheme=path', '--tiebreak=' .. opts.fzf_opts['--tiebreak'], '-f', 'init' }, {
      stdin = table.concat(lines, '\n'),
    })
    :wait()
  eq('lua/aaron/beancount/init.lua', vim.split(ranked.stdout, '\n')[1])
end)

test('quick open: excludes .venv and binaries, ranks shortest paths first, matches full paths', function()
  local qo = require('aaron.quickopen')
  if not qo.has_fzf() then
    return
  end

  local function populate(dir, with_gitignore)
    for _, rel in ipairs({
      'finances/__init__.py',
      'finances/importers/chase/__init__.py',
      'finances/__pycache__/__init__.cpython-312.pyc',
      'finances/init.bin',
      'assets/init.png',
      '.venv/lib/python3.12/site-packages/pkg/__init__.py',
      '.venv/lib/python3.12/site-packages/pkg/init.py',
      '.venv/lib/python3.12/site-packages/pkg/__pycache__/__init__.cpython-312.pyc',
    }) do
      local full = vim.fs.joinpath(dir, rel)
      vim.fn.mkdir(vim.fs.dirname(full), 'p')
      vim.fn.writefile({}, full)
    end
    if with_gitignore then
      vim.fn.mkdir(vim.fs.joinpath(dir, 'ignored_dir'), 'p')
      vim.fn.writefile({}, vim.fs.joinpath(dir, 'ignored_dir', 'init.py'))
      vim.fn.writefile({ 'ignored_dir/' }, vim.fs.joinpath(dir, '.gitignore'))
    end
  end

  local git_dir = vim.fs.joinpath(tmp, 'quickopen-git')
  populate(git_dir, true)
  eq(0, vim.system({ 'git', '-C', git_dir, 'init', '-q' }):wait().code)

  local plain_dir = vim.fs.joinpath(tmp, 'quickopen-plain')
  populate(plain_dir, false)

  -- Opened .venv and binary files stay out of M.recent().
  local saved_cwd = vim.fn.getcwd()
  local okay, err = pcall(function()
    vim.cmd.cd(vim.fn.fnameescape(git_dir))
    vim.cmd('silent! %bwipeout!')
    vim.cmd.edit('.venv/lib/python3.12/site-packages/pkg/init.py')
    vim.cmd.edit('finances/__pycache__/__init__.cpython-312.pyc')
    vim.cmd.edit('finances/init.bin')
    eq({}, qo.recent(), 'recent skips .venv and binary files')
  end)
  vim.cmd.cd(vim.fn.fnameescape(saved_cwd))
  assert(okay, err)

  local opts = require('fzf-lua.config').globals.global
  local tiebreak = opts.fzf_opts['--tiebreak']

  local function run_fzf(lines, query)
    local res = vim
      .system({ 'fzf', '--scheme=path', '--tiebreak=' .. tiebreak, '-f', query }, {
        stdin = table.concat(lines, '\n'),
      })
      :wait()
    eq(0, res.code, 'fzf ' .. query .. ': ' .. (res.stderr or ''))
    return vim.split(res.stdout, '\n', { trimempty = true })
  end

  local function check_cmd(label, cmd, dir, check_gitignore)
    local res = vim.system({ 'sh', '-c', cmd }, { cwd = dir, text = true }):wait()
    eq(0, res.code, label .. ': ' .. res.stderr)
    local lines = vim.split(res.stdout, '\n', { trimempty = true })
    for _, line in ipairs(lines) do
      ok(not line:find('.venv', 1, true), label .. ' leaked .venv: ' .. line)
      ok(not line:find('__pycache__', 1, true), label .. ' leaked __pycache__: ' .. line)
      ok(not line:match('%.pyc$'), label .. ' leaked .pyc: ' .. line)
      ok(not line:match('%.bin$'), label .. ' leaked .bin: ' .. line)
      ok(not line:match('%.png$'), label .. ' leaked .png: ' .. line)
      if check_gitignore then
        ok(not line:find('ignored_dir', 1, true), label .. ' leaked gitignored dir: ' .. line)
      end
    end
    eq(
      { 'finances/__init__.py', 'finances/importers/chase/__init__.py' },
      run_fzf(lines, 'init'),
      label .. ': shortest source path wins for "init"'
    )
    eq(
      'finances/__init__.py',
      run_fzf(lines, 'finances/__init__.py')[1],
      label .. ': typing full path matches'
    )
  end

  -- Clear recent_file so no recent files affect the baseline checks.
  local fzf = package.loaded['fzf-lua']
  package.loaded['fzf-lua'] = { global = function() end }
  local ok_open, err_open = pcall(function()
    vim.cmd.cd(vim.fn.fnameescape(git_dir))
    vim.cmd('silent! %bwipeout!')
    qo.open()
  end)
  vim.cmd.cd(vim.fn.fnameescape(saved_cwd))
  package.loaded['fzf-lua'] = fzf
  assert(ok_open, err_open)

  if vim.fn.executable('rg') == 1 then
    check_cmd('rg', 'rg --hidden ' .. opts.rg_opts, git_dir, true)
  end
  if vim.fn.executable('fd') == 1 then
    check_cmd('fd', 'fd --hidden ' .. opts.fd_opts, git_dir, true)
  end
  local empty_recent = vim.fn.tempname()
  vim.fn.writefile({}, empty_recent)
  check_cmd('fallback (git)', qo.fallback_cmd(empty_recent), git_dir, true)
  check_cmd('fallback (find)', qo.fallback_cmd(empty_recent), plain_dir, false)

  -- Recent file still beats a shorter non-recent path.
  local with_recent = vim.fn.tempname()
  vim.fn.writefile({ 'finances/importers/chase/__init__.py' }, with_recent)
  local res = vim.system({ 'sh', '-c', qo.fallback_cmd(with_recent) }, { cwd = git_dir, text = true }):wait()
  eq(0, res.code, res.stderr)
  local lines = vim.split(res.stdout, '\n', { trimempty = true })
  eq(
    { 'finances/importers/chase/__init__.py', 'finances/__init__.py' },
    run_fzf(lines, 'init'),
    'recent file beats shorter non-recent path'
  )
end)

test('quick open: zero-match fallback reaches .venv and node_modules source files', function()
  local qo = require('aaron.quickopen')
  if not qo.has_fzf() then
    return
  end

  local dir = vim.fs.joinpath(tmp, 'quickopen-deps')
  for _, rel in ipairs({
    'finances/__init__.py',
    'finances/importers/chase/__init__.py',
    '.venv/lib/python3.12/site-packages/pkg/init.py',
    '.venv/lib/python3.12/site-packages/pkg/beancount_parser.py',
    '.venv/lib/python3.12/site-packages/pkg/sub/beancount_parser.py',
    '.venv/lib/python3.12/site-packages/pkg/__pycache__/beancount_parser.cpython-312.pyc',
    'node_modules/pkg/dep_index.js',
    'node_modules/pkg/native.node',
  }) do
    local full = vim.fs.joinpath(dir, rel)
    vim.fn.mkdir(vim.fs.dirname(full), 'p')
    vim.fn.writefile({}, full)
  end
  vim.fn.writefile({ '.venv/', 'node_modules/' }, vim.fs.joinpath(dir, '.gitignore'))
  eq(0, vim.system({ 'git', '-C', dir, 'init', '-q' }):wait().code)

  local empty_recent = vim.fn.tempname()
  vim.fn.writefile({}, empty_recent)

  -- Check all_files_cmd across available walkers and the find fallback.
  local tools = { 'find' }
  if vim.fn.executable('rg') == 1 then
    tools[#tools + 1] = 'rg'
  end
  if vim.fn.executable('fd') == 1 then
    tools[#tools + 1] = 'fd'
  end
  for _, tool in ipairs(tools) do
    local res = vim.system({ 'sh', '-c', qo.all_files_cmd(empty_recent, tool) }, { cwd = dir, text = true }):wait()
    eq(0, res.code, tool .. ': ' .. res.stderr)
    local lines = vim.split(res.stdout, '\n', { trimempty = true })
    local pos = {}
    for i, line in ipairs(lines) do
      pos[line] = i
      ok(not line:match('%.pyc$'), tool .. ' leaked .pyc: ' .. line)
      ok(not line:match('%.node$'), tool .. ' leaked .node: ' .. line)
      ok(not line:find('__pycache__', 1, true), tool .. ' leaked __pycache__: ' .. line)
      ok(not line:find('/.git/', 1, true), tool .. ' leaked .git: ' .. line)
    end
    ok(pos['finances/__init__.py'], tool .. ' lists project source')
    ok(pos['.venv/lib/python3.12/site-packages/pkg/beancount_parser.py'], tool .. ' lists .venv source')
    ok(pos['.venv/lib/python3.12/site-packages/pkg/sub/beancount_parser.py'], tool .. ' lists nested .venv source')
    ok(pos['node_modules/pkg/dep_index.js'], tool .. ' lists node_modules source')
    ok(
      pos['finances/importers/chase/__init__.py'] < pos['.venv/lib/python3.12/site-packages/pkg/beancount_parser.py'],
      tool .. ' puts project source before .venv'
    )
    ok(
      pos['.venv/lib/python3.12/site-packages/pkg/beancount_parser.py']
        < pos['.venv/lib/python3.12/site-packages/pkg/sub/beancount_parser.py'],
      tool .. ' sorts .venv shortest-path-first'
    )
  end

  -- Check the transform: guard used on fzf >= 0.45 (skips empty and global
  -- prefixes, reloads once per picker open, always exits 0).
  local script = vim.fn.tempname()
  local sentinel = vim.fn.tempname()
  local bind = qo.zero_bind(script, sentinel, true)
  local body = assert(bind:match('^transform:(.+)$'))
  local function run_transform(query)
    local cmd = body:gsub('{q}', vim.fn.shellescape(query))
    local res = vim.system({ 'sh', '-c', cmd }, { text = true }):wait()
    eq(0, res.code, 'transform for ' .. query .. ': ' .. res.stderr)
    return res.stdout
  end
  for _, skipped_q in ipairs({ '', '$buf', '@sym', '#ws' }) do
    eq('', run_transform(skipped_q), 'skips ' .. vim.inspect(skipped_q))
    ok(not vim.uv.fs_stat(sentinel), 'no sentinel for ' .. vim.inspect(skipped_q))
  end
  eq(('reload(sh %s)'):format(vim.fn.shellescape(script)), run_transform('beancount_parser.py'))
  ok(vim.uv.fs_stat(sentinel), 'sentinel created on first expansion')
  eq('', run_transform('zzzzz'), 'does not reload twice')

  -- Verify fzf-lua emits the zero bind for both files and global pickers.
  local config = require('fzf-lua.config')
  local core = require('fzf-lua.core')
  for _, name in ipairs({ 'files', 'global' }) do
    local cli = table.concat(core.build_fzf_cli(config.normalize_opts({}, name)), ' ')
    ok(cli:find('zero:', 1, true), name .. ' emits zero bind')
  end

  -- Live interactive fzf PTY test using the real configured command and zero bind.
  local opts = config.globals.global
  local src_cmd = vim.fn.executable('rg') == 1 and ('rg --hidden ' .. opts.rg_opts) or qo.fallback_cmd(empty_recent)
  local zero_arg = 'zero:' .. opts.keymap.fzf.zero
  local pty_helper = [[
import fcntl, os, pty, select, struct, sys, termios, time
src_cmd, tiebreak, zero_arg, query, out_path = sys.argv[1:6]
def read_pty(fd):
    data = os.read(fd, 65536)
    if b'\x1b[6n' in data:
        os.write(fd, b'\x1b[1;1R')
    return data
def drain(fd, s):
    end = time.monotonic() + s
    while time.monotonic() < end:
        r, _, _ = select.select([fd], [], [], 0.05)
        if r:
            try:
                if not read_pty(fd): break
            except OSError:
                break
def drain_idle(fd, quiet=0.4, max_wait=4.0, wait_first=False):
    deadline = time.monotonic() + max_wait
    last_io = time.monotonic()
    seen = not wait_first
    while time.monotonic() < deadline:
        r, _, _ = select.select([fd], [], [], 0.05)
        if r:
            try:
                if not read_pty(fd): break
                seen = True
                last_io = time.monotonic()
            except OSError:
                break
        elif seen and time.monotonic() - last_io >= quiet:
            break
pid, fd = pty.fork()
if pid == 0:
    os.execvp('sh', ['sh', '-c', f'{src_cmd} | fzf --scheme=path --tiebreak="$1" --bind="$2" > "$3"', 'sh', tiebreak, zero_arg, out_path])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack('HHHH', 30, 120, 0, 0))
drain_idle(fd, quiet=0.4, max_wait=4.0, wait_first=True)
for ch in query:
    os.write(fd, ch.encode())
    drain(fd, 0.01)
drain_idle(fd, quiet=0.5, max_wait=4.0)
try:
    os.write(fd, b'\r')
except OSError:
    pass
drain(fd, 0.3)
try:
    os.write(fd, b'\x1b')
except OSError:
    pass
drain(fd, 0.2)
os.waitpid(pid, 0)
os.close(fd)
]]

  local saved_cwd = vim.fn.getcwd()
  local function interactive_pick(query)
    -- Exercise qo.open() so recent_file is refreshed and expanded_file is reset.
    local fzf = package.loaded['fzf-lua']
    package.loaded['fzf-lua'] = { global = function() end }
    local okay, err = pcall(function()
      vim.cmd.cd(vim.fn.fnameescape(dir))
      vim.cmd('silent! %bwipeout!')
      qo.open()
    end)
    vim.cmd.cd(vim.fn.fnameescape(saved_cwd))
    package.loaded['fzf-lua'] = fzf
    assert(okay, err)

    local out = vim.fn.tempname()
    local res = vim
      .system({ 'python3', '-c', pty_helper, src_cmd, opts.fzf_opts['--tiebreak'], zero_arg, query, out }, {
        cwd = dir,
        text = true,
      })
      :wait(15000)
    eq(0, res.code, 'pty fzf ' .. query .. ': ' .. res.stderr)
    return vim.uv.fs_stat(out) and vim.trim(table.concat(vim.fn.readfile(out), '\n')) or ''
  end

  eq('finances/__init__.py', interactive_pick('init'), 'normal source still beats .venv/init.py')
  eq(
    '.venv/lib/python3.12/site-packages/pkg/beancount_parser.py',
    interactive_pick('beancount_parser.py'),
    'typing dependency filename finds shortest match in .venv'
  )
  eq(
    'node_modules/pkg/dep_index.js',
    interactive_pick('dep_index.js'),
    'typing dependency filename finds match in node_modules'
  )
  eq(
    '.venv/lib/python3.12/site-packages/pkg/init.py',
    interactive_pick('.venv/lib/python3.12/site-packages/pkg/init.py'),
    'typing path in .venv navigates to it'
  )
  eq('', interactive_pick('zzzz_no_such_file'), 'nonexistent query terminates cleanly')
end)

test('palette: recently run commands first, kept in shada', function()
  local palette = require('aaron.palette')
  local saved = vim.g.AARON_PALETTE_RECENT
  vim.g.AARON_PALETTE_RECENT = nil
  local first = palette.items(0)[1].title
  ok(first ~= 'Toggle file tree', 'not first by default')
  palette.remember('Toggle spell checking')
  palette.remember('Toggle file tree')
  eq({ 'Toggle file tree', 'Toggle spell checking', first }, vim.tbl_map(function(item)
    return item.title
  end, vim.list_slice(palette.items(0), 1, 3)))
  palette.remember('Toggle spell checking')
  eq({ 'Toggle spell checking', 'Toggle file tree' }, palette.recent(), 'moved to the front, not repeated')
  for i = 1, 60 do
    palette.remember('cmd ' .. i)
  end
  eq(50, #palette.recent(), 'at most 50 remembered')
  palette.remember('Toggle file tree')

  local shada = vim.fs.joinpath(tmp, 'palette.shada')
  vim.cmd.wshada({ vim.fn.fnameescape(shada), bang = true })
  local read = vim
    .system({ 'nvim', '-u', 'NONE', '-i', shada, '--headless', '-c', 'echo g:AARON_PALETTE_RECENT[0]', '-c', 'q' }, {
      text = true,
    })
    :wait()
  eq('Toggle file tree', read.stderr)
  vim.g.AARON_PALETTE_RECENT = saved
end)

-- Editor tabs -------------------------------------------------------------------

--- Only `paths` open, in that order, the last one shown; returns their buffers.
local function open_editors(paths)
  vim.cmd('silent! %bwipeout!')
  local bufs = {}
  for _, path in ipairs(paths) do
    vim.cmd.edit(vim.fn.fnameescape(path))
    bufs[#bufs + 1] = vim.api.nvim_get_current_buf()
  end
  return bufs
end

local function tab_bar()
  return vim.api.nvim_eval_statusline(require('aaron.editors').tabline(), { use_tabline = true }).str
end

test('editor tabs: open files in the tab bar, same names told apart', function()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. '/a', 'p')
  vim.fn.mkdir(dir .. '/b', 'p')
  local bufs = open_editors({ dir .. '/a/x.py', dir .. '/b/x.py', fixtures .. '/notes.md' })
  eq(2, vim.o.showtabline)
  eq(bufs, require('aaron.editors').list())
  eq(' a/x.py  b/x.py  notes.md ', tab_bar())
  vim.bo.modified = true
  ok(tab_bar():find('notes.md ●', 1, true), 'unsaved changes are marked')
  vim.bo.modified = false
  -- The tab bar calls its click handler from Vimscript, the way nvim_eval does.
  local click = require('aaron.editors').tabline():match('%%%d+@([^@]+)@')
  vim.api.nvim_eval(('%s(%d, 1, "l", "    ")'):format(click, bufs[1]))
  eq(bufs[1], vim.api.nvim_get_current_buf(), 'a click shows the file')
  vim.api.nvim_eval(('%s(%d, 1, "m", "    ")'):format(click, bufs[2]))
  eq(' x.py  notes.md ', tab_bar(), 'a middle click closes the file')
  vim.cmd('tabnew')
  ok(tab_bar():find('tab 2/2', 1, true), 'tab pages are counted')
end)

test('editor tabs: gt/gT cycle and <leader>w closes, keeping the sidebar', function()
  local bufs = open_editors({ fixtures .. '/main.beancount', fixtures .. '/broken.beancount', fixtures .. '/notes.md' })
  vim.cmd('Lexplore')
  local tree = vim.api.nvim_get_current_win()
  vim.cmd('wincmd p')
  local editor = vim.api.nvim_get_current_win()
  local editors = require('aaron.editors')
  editors.cycle(1)
  eq(bufs[1], vim.api.nvim_win_get_buf(editor), 'wraps around')
  vim.api.nvim_set_current_win(tree)
  editors.cycle(-1)
  eq(editor, vim.api.nvim_get_current_win(), 'from the sidebar, switches the editor window')
  eq(bufs[3], vim.api.nvim_win_get_buf(editor))
  editors.close()
  eq({ bufs[1], bufs[2] }, editors.list())
  eq(bufs[2], vim.api.nvim_win_get_buf(editor), 'shows the neighbor')
  editors.close()
  editors.close()
  eq(2, #vim.api.nvim_tabpage_list_wins(0), 'closing the last file keeps the layout')
  ok(vim.api.nvim_win_is_valid(tree), 'the tree stays')
  vim.bo.modified = true
  local notices = capture_notices(function()
    editors.close()
  end)
  eq(vim.log.levels.ERROR, notices[1].level, 'unsaved changes are not discarded')
  vim.bo.modified = false
end)

test('editor tabs: g< and g> move the tab; gt and closing follow the new order', function()
  local bufs = open_editors({ fixtures .. '/main.beancount', fixtures .. '/broken.beancount', fixtures .. '/notes.md' })
  local editors = require('aaron.editors')
  vim.cmd.normal('g<')
  eq(' main.beancount  notes.md  broken.beancount ', tab_bar())
  vim.cmd.normal('5g<')
  eq({ bufs[3], bufs[1], bufs[2] }, editors.list(), 'stops at the left end')
  editors.cycle(1)
  eq(bufs[1], vim.api.nvim_get_current_buf(), 'gt walks the new order')
  vim.cmd.normal('g>')
  eq({ bufs[3], bufs[2], bufs[1] }, editors.list())
  vim.cmd.normal('g>')
  eq({ bufs[3], bufs[2], bufs[1] }, editors.list(), 'stops at the right end')
  vim.cmd.edit(vim.fn.tempname())
  eq({ bufs[3], bufs[2], bufs[1], vim.api.nvim_get_current_buf() }, editors.list(), 'a new file goes last')
  editors.close()
  eq(bufs[1], vim.api.nvim_get_current_buf(), 'closing shows the neighbor in the new order')
end)

-- Only a typed command line fires CmdlineLeave. Headless, Neovim echoes it to
-- stderr without ending the line.
local function type_keys(keys)
  vim.api.nvim_feedkeys(vim.keycode(keys), 'xt', false)
  io.stderr:write('\n')
end

test('editor tabs: a typed :q closes the tab, keeping the sidebar', function()
  local bufs = open_editors({ fixtures .. '/main.beancount', fixtures .. '/broken.beancount', fixtures .. '/notes.md' })
  vim.cmd('Lexplore')
  local tree = vim.api.nvim_get_current_win()
  vim.cmd('wincmd p')
  local editor = vim.api.nvim_get_current_win()
  local editors = require('aaron.editors')
  type_keys(':q<CR>')
  eq({ bufs[1], bufs[2] }, editors.list())
  eq(bufs[2], vim.api.nvim_win_get_buf(editor), 'shows the neighbor')
  eq({ tree, editor }, vim.api.nvim_tabpage_list_wins(0), 'keeps the layout')
  eq('q', vim.fn.histget(':', -1), 'history has the :q as typed')
  type_keys(':q<Esc>')
  eq(2, #editors.list(), 'a canceled :q does nothing')
  vim.bo.modified = true
  local notices = capture_notices(function()
    type_keys(':quit<CR>')
    vim.wait(50)
  end)
  eq({ { msg = 'E37: No write since last change (add ! to override)', level = vim.log.levels.ERROR } }, notices)
  eq(2, #editors.list(), 'unsaved changes are not discarded')
  type_keys(':q!<CR>')
  eq({ bufs[1] }, editors.list(), ':q! discards them')
  -- From here :q would quit; see the next tests.
end)

test('editor tabs: with tabs open, :q closes the tree, and any window with the tab bar hidden', function()
  local bufs = open_editors({ fixtures .. '/main.beancount', fixtures .. '/notes.md' })
  local editors = require('aaron.editors')
  vim.cmd('Lexplore')
  type_keys(':q<CR>')
  eq(1, #vim.api.nvim_tabpage_list_wins(0), 'closes the tree')
  vim.cmd('split')
  type_keys(':q<CR>')
  eq(1, #vim.api.nvim_tabpage_list_wins(0), 'closes a split with tabs open')
  eq(bufs, editors.list(), 'keeps all open tabs')
  vim.cmd('split')
  vim.o.showtabline = 0
  type_keys(':q<CR>')
  vim.o.showtabline = 2
  eq(1, #vim.api.nvim_tabpage_list_wins(0), 'closes the split')
  vim.cmd('split')
  type_keys(':2q<CR>')
  eq(1, #vim.api.nvim_tabpage_list_wins(0), ':2q closes window 2')
  eq(bufs, editors.list())
end)

test('editor tabs: with one tab left, :q quits, even from the tree', function()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  vim.fn.writefile({ 'a' }, dir .. '/a.md')
  vim.fn.writefile({ 'b' }, dir .. '/b.md')
  -- Starts nvim on a.md and `args` and types `keys`. Returns '' if it quit,
  -- else the current file and the number of windows.
  local function typed(args, keys)
    local argv = { vim.v.progpath, '--headless', '-u', repo .. '/init.lua', 'a.md' }
    vim.list_extend(argv, args)
    local report = [[:lua io.stdout:write(vim.fn.expand('%:t') .. ' ' .. #vim.api.nvim_list_wins())\r:qa!\r]]
    vim.list_extend(argv, { '-c', ('call feedkeys("%s%s", "t")'):format(keys, report) })
    local res = vim.system(argv, { cwd = dir, text = true }):wait(30000)
    eq(0, res.code, 'exit code for ' .. keys)
    return res.stdout
  end
  local tree = { '-c', 'Lexplore', '-c', 'wincmd p' }
  eq('b.md 1', typed({ 'b.md' }, [[:q\r]]), 'closes the first of two tabs')
  eq('', typed({ 'b.md' }, [[:q\r:q\r]]), 'then quits')
  eq('', typed(tree, [[:q\r]]), 'quits from the file with the tree open')
  eq('', typed({ '-c', 'Lexplore' }, [[:q\r]]), 'quits from the tree')
  eq('', typed({ '-c', 'help', '-c', 'wincmd p' }, [[:q\r]]), 'quits from the file with help open')
  eq('a.md 1', typed({ '-c', 'help' }, [[:q\r]]), 'closes help')
  eq('a.md 1', typed({ '-c', 'split' }, [[:q\r]]), 'closes a split')
  eq('a.md 1', typed(vim.list_extend({ '-c', 'tab split' }, tree), [[:q\r]]), 'closes the tab page if there are more')
  local modified = vim.list_extend({ '-c', 'set modified' }, tree)
  eq('a.md 2', typed(modified, [[:q\r]]), 'unsaved changes are not discarded')
  eq('', typed(modified, [[:q!\r]]), ':q! discards them')
end)

test('editor tabs: Quick Open from the sidebar opens in the editor window', function()
  open_editors({ fixtures .. '/notes.md' })
  local editor = vim.api.nvim_get_current_win()
  vim.cmd('Lexplore')
  local stub = package.loaded['fzf-lua']
  local opened_from
  package.loaded['fzf-lua'] = { global = function()
    opened_from = vim.api.nvim_get_current_win()
  end }
  local qo = require('aaron.quickopen')
  local has = qo.has_fzf
  qo.has_fzf = function()
    return true
  end
  local okay, err = pcall(qo.open)
  qo.has_fzf = has
  package.loaded['fzf-lua'] = stub
  assert(okay, err)
  eq(editor, opened_from)
end)

test('outline: the sidebar follows the editor to another ledger', function()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  vim.fn.writefile({ '* Income', '** Salary' }, dir .. '/other.beancount')
  local bufs = open_editors({ dir .. '/other.beancount', fixtures .. '/main.beancount' })
  local ledger_win = vim.api.nvim_get_current_win()
  vim.fn.maparg('gO', 'n', false, true).callback()
  local sidebar = vim.api.nvim_get_current_win()
  vim.api.nvim_set_current_win(ledger_win)
  vim.api.nvim_set_current_buf(bufs[1])
  eq({ 'Income', '  Salary' }, vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(sidebar), 0, -1, false))
end)

test('palette: formats rows as title + key', function()
  local palette = require('aaron.palette')
  eq('Abc         ,c', palette.format({ title = 'Abc', key = ',c' }, 10))
  eq('Find files', palette.format({ title = 'Find files' }, 10))
  local t = titles(0)
  eq(require('aaron.quickopen').has_fzf() and '' or nil, t['Find files'], 'pickers only with fzf')
  eq('ge', t['Toggle file tree'])
  eq('g<', t['Move editor tab left'], 'a plain <, not <lt>')
  ok((t['Go to symbol in buffer'] or '') ~= '', 'Go to symbol keeps its key hint')
end)

-- Beancount: outline ---------------------------------------------------------

test('outline: symbols mirror the VS Code extension', function()
  local outline = require('aaron.beancount.outline')
  local symbols = outline.symbols(vim.fn.readfile(fixtures .. '/main.beancount'))
  local function shape(list)
    return vim.tbl_map(function(s)
      return { s.name, s.kind, s.range.start.line, s.range['end'].line, shape(s.children) }
    end, list)
  end
  eq({
    {
      'Assets',
      K.Class,
      2,
      17,
      {
        { 'Cash', K.Function, 3, 4, {} },
        { 'Bank', K.Function, 5, 11, { { 'Checking', K.Function, 7, 11, {} } } },
        { 'Vanguard', K.Function, 12, 17, {} },
      },
    },
    { 'Statements', K.Constant, 18, 21, { { '2026-01 statement', K.Constant, 19, 21, {} } } },
    { 'Expenses', K.Class, 22, 25, {} },
  }, shape(symbols))
  eq({ start = { line = 2, character = 2 }, ['end'] = { line = 2, character = 8 } }, symbols[1].selectionRange)
  eq({ line = 4, character = 31 }, symbols[1].children[1].range['end'])
  eq({ line = 25, character = 11 }, symbols[3].range['end'])
end)

test('outline: served to Neovim as LSP document symbols', function()
  vim.cmd.edit(fixtures .. '/main.beancount')
  local buf = vim.api.nvim_get_current_buf()
  eq('beancount', vim.bo[buf].filetype)
  wait_for(function()
    return #vim.lsp.get_clients({ bufnr = buf, name = 'beancount_outline' }) == 1
  end, 3000, 'beancount_outline client')
  local client = vim.lsp.get_clients({ bufnr = buf, name = 'beancount_outline' })[1]
  eq('utf-8', client.offset_encoding)
  local res = vim.lsp.buf_request_sync(buf, 'textDocument/documentSymbol', {
    textDocument = vim.lsp.util.make_text_document_params(buf),
  }, 3000)
  local symbols = res[client.id].result
  eq({ 'Assets', 'Statements', 'Expenses' }, vim.tbl_map(function(s)
    return s.name
  end, symbols))
  eq({ 'Cash', 'Bank', 'Vanguard' }, vim.tbl_map(function(s)
    return s.name
  end, symbols[1].children))
  eq(nil, symbols[1].level, 'internal fields are not sent')
end)

test('outline: gO opens a 32-column sidebar without statements', function()
  vim.cmd.edit(fixtures .. '/main.beancount')
  local ledger_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_cursor(ledger_win, { 16, 0 })
  local gO = vim.fn.maparg('gO', 'n', false, true)
  eq(1, gO.buffer, 'gO is buffer-local')
  gO.callback()
  local win = vim.api.nvim_get_current_win()
  ok(win ~= ledger_win, 'focus moves to the sidebar')
  eq('quickfix', vim.bo.buftype)
  eq(32, vim.api.nvim_win_get_width(win))
  eq(
    { 'Assets', '  Cash', '  Bank', '    Checking', '  Vanguard', 'Expenses' },
    vim.api.nvim_buf_get_lines(0, 0, -1, false)
  )
  eq(5, vim.api.nvim_win_get_cursor(win)[1], 'cursor on the section containing line 16')
  eq(13, vim.fn.getloclist(ledger_win)[5].lnum)
end)

test('outline: header folds', function()
  vim.cmd.edit(fixtures .. '/main.beancount')
  eq('expr', vim.wo.foldmethod)
  eq(99, vim.wo.foldlevel)
  local levels = {}
  for lnum = 1, 26 do
    levels[lnum] = vim.fn.foldlevel(lnum)
  end
  eq({ 0, 0, 1, 2, 2, 2, 2, 3, 3, 3, 3, 3, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 1, 1, 1, 1 }, levels)
  eq('; %s', vim.bo.commentstring)
end)

-- Beancount: gating on the project environment -------------------------------

test('project env: nearest .venv, stops at .git and never uses ~/.venv', function()
  local project_env = require('aaron.project')
  local home = vim.fs.joinpath(tmp, 'home')
  venv(home) -- ~/.venv
  vim.fn.mkdir(home .. '/ledger/sub', 'p')
  vim.fn.writefile({ '' }, home .. '/ledger/sub/x.beancount')
  local saved = vim.env.HOME
  vim.env.HOME = home
  local okay, err = pcall(function()
    vim.cmd.edit(home .. '/ledger/sub/x.beancount')
    eq(nil, project_env.env(0), '~/.venv is not a project environment')
    -- $HOME through a symlink (as on macOS, where /var is a symlink).
    local link = vim.fs.joinpath(tmp, 'home-link')
    assert(vim.uv.fs_symlink(home, link))
    vim.env.HOME = link
    eq(nil, project_env.env(0), '~/.venv is not a project environment via a symlinked $HOME')
    vim.env.HOME = home
    venv(home .. '/ledger')
    eq(vim.uv.fs_realpath(home .. '/ledger'), project_env.env(0).root)
    vim.fn.mkdir(home .. '/ledger/sub/.git', 'p')
    eq(nil, project_env.env(0), 'search stops at .git')
  end)
  vim.env.HOME = saved
  assert(okay, err)
end)

test('project env: tools of an unlisted project never run, with one notice', function()
  local project_env = require('aaron.project')
  local dir = project('py-untrusted')
  vim.fn.writefile({ 'print(1)' }, dir .. '/app.py')
  local env = venv(dir, { ruff = 'exit 0' }, { untrusted = true })
  vim.fn.mkdir(site_packages(env) .. '/debugpy', 'p')
  local notices = capture_notices(function()
    vim.cmd.edit(dir .. '/app.py')
    eq(nil, project_env.env(0))
    local root
    vim.lsp.config.ruff.root_dir(0, function(r)
      root = r
    end)
    eq(nil, root, 'ruff must not start')
    eq(0, vim.fn.exists(':Debug'), 'no :Debug')
    local okay, err = pcall(project_env.lsp_cmd('ruff'), {}, { root_dir = vim.uv.fs_realpath(dir) })
    ok(not okay and tostring(err):find('not listed', 1, true), 'lsp_cmd refuses: ' .. tostring(err))
  end)
  eq(1, #notices, vim.inspect(notices))
  ok(notices[1].msg:find('trusted_directories.txt', 1, true), notices[1].msg)

  trust(vim.uv.fs_realpath(dir))
  eq(vim.uv.fs_realpath(dir), project_env.env(0).root, 'usable once listed')
end)

test('project env: a venv others can write to is refused', function()
  local project_env = require('aaron.project')
  local dir = project('py-writable')
  vim.fn.writefile({ 'print(1)' }, dir .. '/app.py')
  local env = venv(dir)
  vim.cmd.edit(dir .. '/app.py')
  ok(project_env.env(0), 'usable as created')
  for _, case in ipairs({ { env .. '/bin', '777', '755' }, { env .. '/pyvenv.cfg', '666', '644' }, { env, '775', '755' } }) do
    local path, bad, good = unpack(case)
    assert(vim.uv.fs_chmod(path, tonumber(bad, 8)))
    local notices = capture_notices(function()
      eq(nil, project_env.env(0), path .. ' mode ' .. bad)
    end)
    assert(vim.uv.fs_chmod(path, tonumber(good, 8)))
    eq(1, #notices, vim.inspect(notices))
    ok(notices[1].msg:find('writable by group or others', 1, true), notices[1].msg)
    ok(project_env.env(0), 'usable again after chmod ' .. good)
  end
end)

test('beancount: no commands and no server without beancount in the project', function()
  local dir = project('no-venv')
  vim.cmd.edit(dir .. '/main.beancount')
  local buf = vim.api.nvim_get_current_buf()
  eq(0, vim.fn.exists(':BeanCalc'))
  eq(0, vim.fn.exists(':BeanDoctor'))
  eq(0, vim.fn.maparg('<localleader>c', 'n', false, true).buffer or 0)
  eq(0, vim.fn.maparg('<localleader>d', 'n', false, true).buffer or 0)
  ok(vim.fn.maparg('gO', 'n') ~= '', 'the outline needs nothing')
  vim.wait(200)
  eq(0, #vim.lsp.get_clients({ bufnr = buf, name = 'beancount' }))
  local t = titles(buf)
  eq(nil, t['Beancount: calculate line, copy result'])
  eq('gO', t['Beancount: outline sidebar'])
end)

local stub_dir

test('beancount: commands appear when the project venv has beancount', function()
  stub_dir = project('stub-venv')
  venv(stub_dir, { ['bean-check'] = 'exit 0', ['bean-doctor'] = 'echo "doctor $*"' })
  vim.cmd.edit(stub_dir .. '/main.beancount')
  local buf = vim.api.nvim_get_current_buf()
  eq(2, vim.fn.exists(':BeanCalc'))
  eq(2, vim.fn.exists(':BeanDoctor'))
  eq('<Cmd>BeanCalc<CR>', vim.fn.maparg('<localleader>c', 'n'))
  local t = titles(buf)
  eq(',c', t['Beancount: calculate line, copy result'])
  eq(',d', t['Beancount: bean-doctor context'])
  -- Built-in commenting isn't shadowed by BeanCalc.
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.cmd.normal('gcc')
  eq('; option "title" "Test ledger"', vim.api.nvim_get_current_line())
  vim.cmd.normal('gcc')
  -- The venv has beancount but not beancount-lsp, so no server starts.
  vim.wait(200)
  eq(0, #vim.lsp.get_clients({ bufnr = buf, name = 'beancount' }))
end)

test('beancount: the server comes only from the project venv, never PATH', function()
  local dir = project('lsp-path')
  local env = venv(dir)
  vim.cmd.edit(dir .. '/main.beancount')
  local buf = vim.api.nvim_get_current_buf()
  local function root()
    local got
    vim.lsp.config.beancount.root_dir(buf, function(r)
      got = r
    end)
    return got
  end
  -- A beancount-lsp on PATH (here: a stub dir prepended to $PATH) is ignored.
  local bin = vim.fs.joinpath(tmp, 'global-bin')
  vim.fn.mkdir(bin, 'p')
  vim.fn.writefile({ '#!/bin/sh' }, bin .. '/beancount-lsp')
  vim.uv.fs_chmod(bin .. '/beancount-lsp', tonumber('755', 8))
  local saved = vim.env.PATH
  vim.env.PATH = bin .. ':' .. saved
  local okay, err = pcall(function()
    eq(nil, root(), 'beancount-lsp on PATH must not activate the server')
    -- Stub only; checked through root_dir, never started.
    vim.fn.writefile({ '#!/bin/sh' }, env .. '/bin/beancount-lsp')
    vim.uv.fs_chmod(env .. '/bin/beancount-lsp', tonumber('755', 8))
    eq(vim.uv.fs_realpath(dir), root())
  end)
  vim.env.PATH = saved
  assert(okay, err)
end)

test('beancount: the server\'s own balance check is not shown', function()
  local handlers = vim.lsp.config.beancount.handlers
  local sample = {
    { source = 'beancount (inference)', message = 'Transaction does not balance: (13.698 GOOG)' },
    { source = 'beancount (parser)', message = 'syntax error' },
    { source = 'beancount (pyo3)', message = 'Invalid reference to unknown account' },
  }
  local function sources(list)
    return vim.tbl_map(function(d)
      return d.source
    end, list)
  end

  local real_pub = vim.lsp.diagnostic.on_publish_diagnostics
  local seen
  vim.lsp.diagnostic.on_publish_diagnostics = function(_, result)
    seen = result.diagnostics
  end
  local ok_call, call_err = pcall(handlers['textDocument/publishDiagnostics'], nil, {
    uri = 'file:///x.beancount',
    diagnostics = vim.deepcopy(sample),
  }, { method = 'textDocument/publishDiagnostics', client_id = 1 })
  vim.lsp.diagnostic.on_publish_diagnostics = real_pub
  ok(ok_call, call_err)
  eq({ 'beancount (parser)', 'beancount (pyo3)' }, sources(seen))

  local real_pull = vim.lsp.diagnostic.on_diagnostic
  local seen_pull
  vim.lsp.diagnostic.on_diagnostic = function(_, result)
    seen_pull = result
  end
  ok_call, call_err = pcall(handlers['textDocument/diagnostic'], nil, {
    kind = 'full',
    items = vim.deepcopy(sample),
    relatedDocuments = {
      ['file:///y.beancount'] = { kind = 'full', items = vim.deepcopy(sample) },
      ['file:///z.beancount'] = { kind = 'unchanged', resultId = '1' },
    },
  }, { method = 'textDocument/diagnostic', client_id = 1, bufnr = 1 })
  vim.lsp.diagnostic.on_diagnostic = real_pull
  ok(ok_call, call_err)
  eq({ 'beancount (parser)', 'beancount (pyo3)' }, sources(seen_pull.items))
  eq({ 'beancount (parser)', 'beancount (pyo3)' }, sources(seen_pull.relatedDocuments['file:///y.beancount'].items))
end)

test('beancount: :BeanCalc rewrites the line and copies the result', function()
  vim.cmd.edit(stub_dir .. '/main.beancount')
  local reg = vim.fn.has('clipboard') == 1 and '+' or '"'
  vim.api.nvim_win_set_cursor(0, { 26, 0 })
  vim.cmd('BeanCalc')
  eq('; 0.1 + 0.2 = 0.3', vim.api.nvim_get_current_line())
  eq('0.3', vim.fn.getreg(reg))
  vim.api.nvim_win_set_cursor(0, { 16, 0 })
  vim.cmd('BeanCalc')
  eq('  Assets:Vanguard:IRA 10.673 VFIFXG {127.64 USD} ; = 1362.30172', vim.api.nvim_get_current_line())
  eq('1362.30172', vim.fn.getreg(reg))
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  local okay, err = pcall(vim.cmd, 'BeanCalc')
  ok(not okay and tostring(err):find('parse error', 1, true), 'error reported: ' .. tostring(err))
  eq('option "title" "Test ledger"', vim.api.nvim_get_current_line())
end)

test('beancount: :BeanDoctor shows bean-doctor output in a scratch tab', function()
  vim.cmd.edit(stub_dir .. '/main.beancount')
  local file = vim.api.nvim_buf_get_name(0)
  local function run(cmd, suffix)
    local tabs = #vim.api.nvim_list_tabpages()
    vim.cmd(cmd)
    wait_for(function()
      return #vim.api.nvim_list_tabpages() == tabs + 1
    end, 5000, 'scratch tab for ' .. cmd)
    ok(vim.endswith(vim.api.nvim_buf_get_name(0), suffix), vim.api.nvim_buf_get_name(0))
    eq('', vim.bo.filetype)
    eq('nofile', vim.bo.buftype)
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    vim.cmd.tabclose()
    return lines
  end
  vim.api.nvim_win_set_cursor(0, { 15, 0 })
  eq({ ('doctor context %s %s:15'):format(file, file) }, run('BeanDoctor', 'main.context.15.beancount'))
  eq({ ('doctor linked %s %s:15'):format(file, file) }, run('BeanDoctor linked', 'main.linked.15.beancount'))
  eq({ ('doctor region %s %s:9:11'):format(file, file) }, run('9,11BeanDoctor region', 'main.region.9-11.beancount'))
end)

test('beancount: vim.g.beancount_main is resolved against the project root', function()
  vim.g.beancount_main = 'main.beancount'
  local okay, err = pcall(function()
    eq(stub_dir .. '/main.beancount', require('aaron.beancount').main_file(stub_dir, 'other'))
  end)
  vim.g.beancount_main = nil
  assert(okay, err)
  eq('other', require('aaron.beancount').main_file(stub_dir, 'other'))
end)

-- Python: language servers and debugger, gated on the project venv -----------

test('python: language servers only from the project venv', function()
  local dir = project('py-lsp')
  vim.fn.writefile({ 'print(1)' }, dir .. '/app.py')
  local env = venv(dir)
  vim.cmd.edit(dir .. '/app.py')
  local buf = vim.api.nvim_get_current_buf()
  local function root_of(name)
    local root
    vim.lsp.config[name].root_dir(buf, function(r)
      root = r
    end)
    return root
  end
  for _, name in ipairs({ 'pyright', 'ruff' }) do
    eq(nil, root_of(name), name .. ' without its executable')
  end
  -- Stubs only; they're checked through root_dir, never started.
  for _, exe in ipairs({ 'pyright-langserver', 'ruff' }) do
    vim.fn.writefile({ '#!/bin/sh' }, env .. '/bin/' .. exe)
    vim.uv.fs_chmod(env .. '/bin/' .. exe, tonumber('755', 8))
  end
  eq(vim.uv.fs_realpath(dir), root_of('pyright'))
  eq(vim.uv.fs_realpath(dir), root_of('ruff'))
end)

test('project env: lsp_cmd runs the venv executable with exactly the given args', function()
  local dir = project('lsp-cmd')
  local out = dir .. '/argv'
  venv(dir, { server = ('printf "%%s\\n" "$0" "$@" > %s; printf "%%s\\n" "$VIRTUAL_ENV" >> %s'):format(out, out) })
  local rpc = require('aaron.project').lsp_cmd('server', { '--stdio' })({}, { root_dir = dir })
  wait_for(function()
    return vim.uv.fs_stat(out) ~= nil and #vim.fn.readfile(out) == 3
  end, 5000, 'stub server to run')
  rpc.terminate()
  eq({ dir .. '/.venv/bin/server', '--stdio', dir .. '/.venv' }, vim.fn.readfile(out))
end)

test('lsp: gd jumps to definition across files', function()
  local dir = project('lsp-gd')
  local target = dir .. '/defs.py'
  local caller = dir .. '/app.py'
  vim.fn.writefile({ '# header', 'class Foo:', '  pass' }, target)
  vim.fn.writefile({ 'from defs import Foo' }, caller)
  vim.cmd.edit(caller)
  local buf = vim.api.nvim_get_current_buf()
  local target_uri = vim.uri_from_fname(target)
  local id = assert(vim.lsp.start({
    name = 'stub-def',
    root_dir = dir,
    cmd = function(dispatchers)
      local closing = false
      local req_id = 0
      return {
        request = function(method, _, callback)
          if method == 'initialize' then
            callback(nil, { capabilities = { definitionProvider = true, positionEncoding = 'utf-8' } })
          elseif method == 'textDocument/definition' then
            callback(nil, {
              uri = target_uri,
              range = {
                start = { line = 1, character = 6 },
                ['end'] = { line = 1, character = 9 },
              },
            })
          elseif method == 'shutdown' then
            callback(nil, nil)
          elseif callback then
            callback({ code = vim.lsp.protocol.ErrorCodes.MethodNotFound, message = method }, nil)
          end
          req_id = req_id + 1
          return true, req_id
        end,
        notify = function(method)
          if method == 'exit' then
            dispatchers.on_exit(0, 15)
          end
          return true
        end,
        is_closing = function()
          return closing
        end,
        terminate = function()
          closing = true
        end,
      }
    end,
  }, { bufnr = buf }))
  local okay, err = pcall(function()
    wait_for(function()
      local client = vim.lsp.get_client_by_id(id)
      return client ~= nil and client.initialized
    end, 5000, 'stub client initialized')
    vim.api.nvim_win_set_cursor(0, { 1, 17 })
    vim.cmd('normal gd')
    wait_for(function()
      return vim.uv.fs_realpath(vim.api.nvim_buf_get_name(0)) == vim.uv.fs_realpath(target)
    end, 5000, 'gd to jump to definition')
    eq({ 2, 6 }, vim.api.nvim_win_get_cursor(0))
  end)
  local client = vim.lsp.get_client_by_id(id)
  if client then
    client:stop(true)
  end
  assert(okay, err)
end)

test('python: :Debug and F-keys only with debugpy in the project', function()
  local dir = project('py-debug')
  vim.fn.writefile({ 'print(1)' }, dir .. '/app.py')
  local env = venv(dir)
  vim.cmd.edit(dir .. '/app.py')
  eq(0, vim.fn.exists(':Debug'))
  eq(0, vim.fn.exists(':DebugTest'))
  eq(0, vim.fn.exists(':DebugLast'))
  eq('', vim.fn.maparg('<F5>', 'n'))
  eq(nil, titles(0)['Debug: test at cursor'])
  eq(nil, titles(0)['Debug: rerun last'])
  vim.fn.mkdir(site_packages(env) .. '/debugpy', 'p')
  vim.fn.writefile({}, site_packages(env) .. '/debugpy/__init__.py')
  vim.bo.filetype = 'python' -- re-run the ftplugin
  eq(2, vim.fn.exists(':Debug'))
  eq(2, vim.fn.exists(':DebugTest'))
  eq(2, vim.fn.exists(':DebugLast'))
  eq('Debug: start/continue', vim.fn.maparg('<F5>', 'n', false, true).desc)
  eq('Debug: toggle breakpoint', vim.fn.maparg('<F9>', 'n', false, true).desc)
  eq(':DebugTest', titles(0)['Debug: test at cursor'])
  eq(':DebugLast', titles(0)['Debug: rerun last'])
  eq(0, vim.fn.exists(':DapContinue'), 'nvim-dap still not loaded')

  -- Rerun last before nvim-dap is loaded notifies without loading nvim-dap.
  local notices = capture_notices(function()
    vim.cmd('DebugLast')
  end)
  eq(1, #notices)
  ok(notices[1].msg:find('No configuration', 1, true), notices[1].msg)
  eq(0, vim.fn.exists(':DapContinue'), 'DebugLast did not load nvim-dap')
end)

test('python: test_at_cursor finds tests inside multiline bodies, strings, signatures and classes', function()
  local dap_mod = require('aaron.dap')
  vim.api.nvim_buf_set_lines(0, 0, -1, false, {
    'import pytest', -- 1
    'import unittest', -- 2
    '', -- 3
    'def helper():', -- 4
    '    return 1', -- 5
    '', -- 6
    'def test_top():', -- 7
    '    def inner():', -- 8
    '        return 2', -- 9
    '', -- 10
    '    assert inner() == 2', -- 11
    '', -- 12
    '@pytest.mark.parametrize(', -- 13
    '    "x",', -- 14
    '    [1, 2],', -- 15
    ')', -- 16
    '@pytest.mark.slow', -- 17
    'async def test_async(x):', -- 18
    '    assert x > 0', -- 19
    '', -- 20
    'class TestMath:', -- 21
    '    def setup_method(self):', -- 22
    '        self.x = 1', -- 23
    '', -- 24
    '    def test_add(self):', -- 25
    '        assert self.x + 1 == 2', -- 26
    '', -- 27
    '    class TestNested:', -- 28
    '        def test_deep(self):', -- 29
    '            pass', -- 30
    '', -- 31
    'class MathTests(', -- 32
    '    unittest.TestCase,', -- 33
    '):', -- 34
    '    def test_sub(self):', -- 35
    '        self.assertEqual(2 - 1, 1)', -- 36
    '', -- 37
    'def test_cash_flow_for_sale(', -- 38
    '    tmp_path,', -- 39
    ') -> None:', -- 40
    '    ledger = """', -- 41
    '2020-01-01 open Assets:Cash USD', -- 42
    '2020-01-01 * "Buy"', -- 43
    '"""', -- 44
    '# col-0 comment inside test', -- 45
    '    items = [', -- 46
    '1,', -- 47
    '    ]', -- 48
    '    assert ledger and items', -- 49
    '    # trailing comment', -- 50
  })

  local function target_at(row)
    local found = dap_mod.test_at_cursor(0, row)
    return found and found.target or nil
  end

  eq(nil, dap_mod.test_at_cursor(0, 1), 'module import')
  eq(nil, dap_mod.test_at_cursor(0, 5), 'non-test function')
  eq({ classes = {}, func = 'test_top', target = 'test_top' }, dap_mod.test_at_cursor(0, 7), 'def header')
  eq('test_top', target_at(9), 'nested helper inside test')
  eq('test_top', target_at(10), 'blank line inside test')
  eq(nil, target_at(12), 'blank line between tests')
  eq('test_async', target_at(13), 'multiline decorator start')
  eq('test_async', target_at(14), 'inside multiline decorator')
  eq('test_async', target_at(16), 'multiline decorator closing paren')
  eq('test_async', target_at(17), 'decorator above async test')
  eq('test_async', target_at(19), 'async test body')
  eq({ classes = { 'TestMath' }, func = nil, target = 'TestMath' }, dap_mod.test_at_cursor(0, 21), 'test class header')
  eq('TestMath', target_at(23), 'non-test method in test class')
  eq('TestMath', target_at(24), 'blank line in test class')
  eq(
    { classes = { 'TestMath' }, func = 'test_add', target = 'TestMath::test_add' },
    dap_mod.test_at_cursor(0, 26),
    'method in test class'
  )
  eq(
    { classes = { 'TestMath', 'TestNested' }, func = 'test_deep', target = 'TestMath::TestNested::test_deep' },
    dap_mod.test_at_cursor(0, 30),
    'nested test class method'
  )
  eq('MathTests', target_at(32), 'multiline unittest.TestCase header')
  eq('MathTests::test_sub', target_at(36), 'unittest.TestCase method')
  eq('test_cash_flow_for_sale', target_at(38), 'multiline def header')
  eq('test_cash_flow_for_sale', target_at(39), 'multiline def parameter')
  eq('test_cash_flow_for_sale', target_at(40), 'multiline def closing paren')
  eq('test_cash_flow_for_sale', target_at(42), 'col-0 line inside triple-quoted string')
  eq('test_cash_flow_for_sale', target_at(44), 'closing triple quotes at col 0')
  eq('test_cash_flow_for_sale', target_at(45), 'col-0 comment inside test')
  eq('test_cash_flow_for_sale', target_at(47), 'col-0 line inside multiline list')
  eq('test_cash_flow_for_sale', target_at(49), 'statement after triple-quoted string and multiline def')
  eq('test_cash_flow_for_sale', target_at(50), 'indented trailing comment inside test')
end)

test('python: :Debug subcommands pick their configurations by name', function()
  local dir = project('py-debug-sub')
  local file = dir .. '/test_app.py'
  vim.fn.writefile({
    'x = 1',
    'class TestApp:',
    '    def test_one(self):',
    '        assert True',
  }, file)
  local env = venv(dir)
  vim.fn.mkdir(site_packages(env) .. '/debugpy', 'p')
  vim.fn.writefile({}, site_packages(env) .. '/debugpy/__init__.py')
  vim.cmd.edit(file)

  vim.cmd.packadd('nvim-dap')
  local dap = require('dap')
  local orig_run, orig_last, ran, reruns = dap.run, dap.run_last, {}, 0
  dap.run = function(config)
    ran[#ran + 1] = config
  end
  dap.run_last = function()
    reruns = reruns + 1
  end
  local notices
  local okay, err = pcall(function()
    vim.cmd('Debug')
    vim.cmd('Debug pytest')
    vim.cmd('Debug attach')
    vim.cmd('Debug attach example.test:1234')
    vim.api.nvim_win_set_cursor(0, { 4, 0 })
    vim.cmd('DebugTest')
    vim.cmd('Debug test')
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    notices = capture_notices(function()
      vim.cmd('DebugTest')
    end)
    vim.cmd('DebugLast')
    vim.cmd('Debug last')
  end)
  dap.run, dap.run_last = orig_run, orig_last
  assert(okay, err)
  eq({
    'Python: current file',
    'Python: pytest current file',
    'Python: attach to debugpy on localhost:5678',
    'Python: attach to debugpy on example.test:1234',
    'Python: pytest TestApp::test_one',
    'Python: pytest TestApp::test_one',
  }, vim.tbl_map(function(c)
    return c.name
  end, ran))
  eq('pytest', ran[2].module)
  eq({ host = 'example.test', port = 1234 }, ran[4].connect)
  eq('pytest', ran[5].module)
  eq({ (vim.uv.fs_realpath(file) or file) .. '::TestApp::test_one' }, ran[5].args)
  eq(vim.uv.fs_realpath(dir), ran[5].cwd)
  eq(vim.uv.fs_realpath(dir) .. '/.venv/bin/python', ran[5].python)
  eq(1, #notices)
  ok(notices[1].msg:find('No test at cursor', 1, true), notices[1].msg)
  eq(2, reruns)
  eq(3, #dap.configurations.python)

  -- Once nvim-dap is loaded, Debug: rerun last is in the palette from any buffer.
  vim.cmd.enew()
  ok(titles(0)['Debug: rerun last'] ~= nil, 'Debug: rerun last available in non-Python buffer')
end)

test('python: test_runner supports unittest preset and custom runner functions', function()
  local dir = project('py-debug-runner')
  local sub = dir .. '/pkg/reports'
  vim.fn.mkdir(sub, 'p')
  local file = sub .. '/test_returns.py'
  vim.fn.writefile({
    'def test_cash_flow():',
    '    assert True',
    '',
    'class TestReturns:',
    '    def test_sale(self):',
    '        assert True',
  }, file)
  local env = venv(dir)
  vim.fn.mkdir(site_packages(env) .. '/debugpy', 'p')
  vim.fn.writefile({}, site_packages(env) .. '/debugpy/__init__.py')
  vim.cmd.edit(file)

  vim.cmd.packadd('nvim-dap')
  local dap = require('dap')
  local dap_mod = require('aaron.dap')
  local orig_run, orig_runner = dap.run, dap_mod.test_runner
  local ran, seen_ctx, bad_notices = {}, nil, nil
  dap.run = function(config)
    ran[#ran + 1] = config
  end
  local okay, err = pcall(function()
    dap_mod.test_runner = 'unittest'
    vim.api.nvim_win_set_cursor(0, { 6, 0 })
    vim.cmd('DebugTest')

    dap_mod.test_runner = function(ctx)
      seen_ctx = ctx
      return {
        program = ctx.env.root .. '/scripts/test.py',
        args = { ctx.relpath, '--test', ctx.func },
        env = { CUSTOM = '1' },
      }
    end
    vim.api.nvim_win_set_cursor(0, { 2, 0 })
    vim.cmd('DebugTest')

    -- Attach configs don't receive launch-only defaults (cwd, python, console).
    dap_mod.test_runner = function()
      return { request = 'attach', connect = { host = '127.0.0.1', port = 5679 } }
    end
    vim.cmd('DebugTest')

    -- Returning nil aborts without launching.
    dap_mod.test_runner = function()
      return nil
    end
    vim.cmd('DebugTest')

    dap_mod.test_runner = 'bogus'
    bad_notices = capture_notices(function()
      vim.cmd('DebugTest')
    end)
  end)
  dap.run, dap_mod.test_runner = orig_run, orig_runner
  assert(okay, err)

  eq(3, #ran)
  eq('unittest', ran[1].module)
  eq({ 'pkg.reports.test_returns.TestReturns.test_sale' }, ran[1].args)
  eq('Python: unittest pkg.reports.test_returns.TestReturns.test_sale', ran[1].name)

  local real_dir = vim.uv.fs_realpath(dir)
  eq('pkg/reports/test_returns.py', seen_ctx.relpath)
  eq('pkg.reports.test_returns', seen_ctx.module)
  eq({}, seen_ctx.classes)
  eq('test_cash_flow', seen_ctx.func)
  eq('test_cash_flow', seen_ctx.target)
  eq(2, seen_ctx.row)

  eq(real_dir .. '/scripts/test.py', ran[2].program)
  eq(nil, ran[2].module, 'no stray pytest module on custom runner')
  eq({ 'pkg/reports/test_returns.py', '--test', 'test_cash_flow' }, ran[2].args)
  eq({ CUSTOM = '1' }, ran[2].env)
  eq(real_dir, ran[2].cwd)
  eq(real_dir .. '/.venv/bin/python', ran[2].python)
  eq('Python: test test_cash_flow', ran[2].name)

  eq('attach', ran[3].request)
  eq('python', ran[3].type)
  eq({ host = '127.0.0.1', port = 5679 }, ran[3].connect)
  eq(nil, ran[3].cwd)
  eq(nil, ran[3].python)
  eq(nil, ran[3].console)

  eq(1, #bad_notices)
  ok(bad_notices[1].msg:find('unknown test_runner', 1, true), bad_notices[1].msg)
end)

test('python: the debug adapter runs isolated (-I) from the project Python', function()
  local adapter
  require('aaron.dap').adapter(function(a)
    adapter = a
  end, { request = 'launch', python = '/project/.venv/bin/python' })
  eq('/project/.venv/bin/python', adapter.command)
  eq({ '-I', '-m', 'debugpy.adapter' }, adapter.args)
end)

-- Trusted directories ----------------------------------------------------------

--- A directory whose .nvim/ scripts append their name to vim.g.trust_log.
local function trust_dir(name, scripts)
  local dir = vim.fs.joinpath(tmp, name)
  vim.fn.mkdir(dir .. '/.nvim', 'p')
  for _, script in ipairs(scripts or { 'init' }) do
    vim.fn.writefile({
      ('vim.g.trust_log = (vim.g.trust_log or "") .. "%s:%s "'):format(vim.fs.basename(name), script),
    }, ('%s/.nvim/%s.lua'):format(dir, script))
  end
  return dir
end

--- Run fn with the allowlist set to `lines` and vim.notify captured.
local function with_allowlist(lines, fn)
  local saved = vim.uv.fs_stat(allowlist) and vim.fn.readfile(allowlist)
  vim.fn.writefile(lines, allowlist)
  local okay, err = pcall(capture_notices, fn)
  if saved then
    vim.fn.writefile(saved, allowlist)
  else
    vim.fn.delete(allowlist)
  end
  vim.g.trust_log = nil
  assert(okay, err)
end

test('trust: a hand-edited trusted_directories.txt, no commands', function()
  eq(
    vim.fs.joinpath(vim.fs.dirname(vim.fn.stdpath('config')), 'trusted_directories.txt'),
    require('aaron.trust').allowlist_file()
  )
  for _, cmd in ipairs({ ':TrustRepo', ':UntrustRepo', ':TrustedRepos' }) do
    eq(0, vim.fn.exists(cmd), cmd)
  end
end)

test('trust: .nvim/ of an unlisted directory does not run', function()
  local dir = trust_dir('untrusted')
  with_allowlist({}, function(notices)
    eq(false, require('aaron.trust').load(dir))
    eq(nil, vim.g.trust_log)
    eq(1, #notices)
    ok(notices[1].msg:find('trusted_directories.txt', 1, true), notices[1].msg)
  end)
end)

test('trust: a listed directory runs .nvim/*.lua in name order', function()
  local dir = trust_dir('trusted', { 'b', 'a', 'init' })
  vim.fn.writefile({ 'not lua' }, dir .. '/.nvim/notes.txt')
  with_allowlist({ '# comment', '', dir }, function(notices)
    eq(true, require('aaron.trust').load(dir))
    eq('trusted:a trusted:b trusted:init ', vim.g.trust_log)
    eq(0, #notices)
  end)
end)

test('trust: exact paths only, symlinks resolved, errors reported', function()
  local trust = require('aaron.trust')
  local parent = trust_dir('trust-parent')
  local child = trust_dir('trust-parent/child')
  local sub = trust_dir('trust-sub')
  local link = vim.fs.joinpath(tmp, 'trust-link')
  assert(vim.uv.fs_symlink(sub, link))
  local broken = trust_dir('trust-broken')
  vim.fn.writefile({ 'error("boom")' }, broken .. '/.nvim/init.lua')
  with_allowlist({ parent, link, broken }, function(notices)
    eq(false, trust.load(child), 'a listed parent does not trust a directory inside it')
    eq(true, trust.load(sub), 'listed through a symlink')
    eq('trust-sub:init ', vim.g.trust_log)
    local okay, err = pcall(trust.load, broken)
    ok(not okay and tostring(err):find('boom', 1, true), 'errors propagate: ' .. tostring(err))
  end)
end)

test('trust: only the directory nvim starts in, only at startup', function()
  local dir = trust_dir('startup')
  vim.fn.mkdir(dir .. '/sub', 'p')
  with_allowlist({ dir }, function()
    local function start_in(cwd)
      return vim
        .system({
          vim.v.progpath,
          '--headless',
          '-u',
          repo .. '/init.lua',
          '-c',
          'lua io.stdout:write(tostring(vim.g.trust_log))',
          '-c',
          'qa!',
        }, { cwd = cwd, text = true })
        :wait(30000).stdout
    end
    eq('startup:init ', start_in(dir))
    eq('nil', start_in(dir .. '/sub'), 'no search upward from a subdirectory')

    local cwd = vim.fn.getcwd()
    vim.cmd.cd(vim.fn.fnameescape(dir))
    vim.cmd.cd(vim.fn.fnameescape(cwd))
    eq(nil, vim.g.trust_log, ':cd into a trusted directory loads nothing')
  end)
end)

-- Sessions -------------------------------------------------------------------

test('session: a project started without files reopens its tabs', function()
  local dir = project('session')
  local plain = vim.fs.joinpath(tmp, 'session-plain')
  vim.fn.mkdir(plain, 'p')
  local file = require('aaron.session').file(vim.uv.fs_realpath(dir))
  vim.fn.delete(file)

  --- Start nvim in `cwd`, run `cmd` once the session is restored and quit;
  --- returns the files shown in its tabs.
  local function start_in(cwd, args, cmd)
    local argv = { vim.v.progpath, '--headless', '-u', repo .. '/init.lua' }
    vim.list_extend(argv, args)
    -- -c runs before VimEnter, when the session is restored.
    vim.list_extend(argv, {
      '-c',
      'autocmd VimEnter * ++once ++nested ' .. (cmd and cmd .. ' | ' or '') .. 'lua _G.report()',
      '-c',
      [[lua function _G.report()
        io.stdout:write(table.concat(vim.tbl_map(function(t)
          return vim.fs.basename(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(vim.api.nvim_tabpage_get_win(t))))
        end, vim.api.nvim_list_tabpages()), ' '))
        vim.cmd('qa!')
      end]],
    })
    return vim.system(argv, { cwd = cwd, text = true }):wait(30000).stdout
  end

  eq('notes.md main.beancount', start_in(dir, {}, 'edit notes.md | tabedit main.beancount'))
  ok(vim.uv.fs_stat(file), 'saved on exit')
  eq('broken.beancount', start_in(dir, { 'broken.beancount' }), 'files on the command line win')
  eq('notes.md main.beancount', start_in(dir, {}), 'restored, and not overwritten by the run with a file')
  eq('main.beancount', start_in(dir, {}, 'tabclose 1'))
  eq('main.beancount', start_in(dir, {}))
  vim.fn.writefile({ 'not_a_command' }, file)
  start_in(dir, {}, 'edit notes.md')
  eq('notes.md', start_in(dir, {}), 'a session that fails to load is replaced at exit')
  eq('', start_in(plain, {}), 'not a project')
  eq(nil, vim.uv.fs_stat(require('aaron.session').file(vim.uv.fs_realpath(plain))))
  vim.fn.delete(file)
end)

test('session: the file tree comes back as a tree that :Lexplore toggles', function()
  local dir = project('session-tree')
  local file = require('aaron.session').file(vim.uv.fs_realpath(dir))
  vim.fn.delete(file)

  -- Returns the current tab page's windows as `filetype:name[/width]`, then
  -- the current window's filetype.
  local function start(cmd)
    local argv = { vim.v.progpath, '--headless', '-u', repo .. '/init.lua', '-c',
      'autocmd VimEnter * ++once ++nested ' .. (cmd and cmd .. ' | ' or '') .. 'lua _G.report()', '-c',
      [[lua function _G.report()
        io.stdout:write(table.concat(vim.tbl_map(function(win)
          local buf = vim.api.nvim_win_get_buf(win)
          local ft = vim.bo[buf].filetype
          return ft .. ':' .. vim.fs.basename(vim.api.nvim_buf_get_name(buf))
            .. (ft == 'netrw' and '/' .. vim.api.nvim_win_get_width(win) or '')
        end, vim.api.nvim_tabpage_list_wins(0)), ' ') .. ' at ' .. vim.bo.filetype)
        vim.cmd('qa')
      end]] }
    return vim.system(argv, { cwd = dir, text = true }):wait(30000).stdout
  end

  local tree = 'netrw:NetrwTreeListing/35 markdown:notes.md at '
  eq(tree .. 'markdown', start('edit notes.md | Lexplore | vertical resize 35 | wincmd p'))
  eq(tree .. 'markdown', start(), 'restored')
  eq('markdown:notes.md at markdown', start('Lexplore'), 'the restored tree toggles closed')
  start('Lexplore | vertical resize 35')
  eq(tree .. 'netrw', start(), 'focus stays in the tree')
  vim.fn.delete(file)
end)

test('session: moved tabs keep their order', function()
  local dir = project('session-order')
  local file = require('aaron.session').file(vim.uv.fs_realpath(dir))
  vim.fn.delete(file)

  -- Returns the files in the tab bar.
  local function start(cmd)
    local argv = { vim.v.progpath, '--headless', '-u', repo .. '/init.lua', '-c',
      'autocmd VimEnter * ++once ++nested ' .. (cmd and cmd .. ' | ' or '') .. 'lua _G.report()', '-c',
      [[lua function _G.report()
        io.stdout:write(table.concat(vim.tbl_map(function(buf)
          return vim.fs.basename(vim.api.nvim_buf_get_name(buf))
        end, require('aaron.editors').list()), ' '))
        vim.cmd('qa')
      end]] }
    return vim.system(argv, { cwd = dir, text = true }):wait(30000).stdout
  end

  local moved = 'notes.md main.beancount broken.beancount'
  eq(moved, start('edit main.beancount | edit broken.beancount | edit notes.md | exe "normal 2g<"'))
  eq(moved, start(), 'restored')
  vim.fn.delete(file)
end)

-- Markdown -------------------------------------------------------------------

test('markdown: spell, built-in gO, :MarkdownPreview only with pandoc', function()
  local dir = project('md')
  vim.cmd.edit(dir .. '/notes.md')
  ok(vim.wo.spell, 'spell')
  ok(vim.fn.maparg('gO', 'n') ~= '', 'built-in gO')
  if vim.fn.executable('pandoc') == 0 then
    eq(0, vim.fn.exists(':MarkdownPreview'))
    return
  end
  eq(2, vim.fn.exists(':MarkdownPreview'))
  eq(',m', titles(0)['Markdown: preview in browser (pandoc)'])
  local opened
  local orig = vim.ui.open
  vim.ui.open = function(path)
    opened = path
  end
  local okay, err = pcall(function()
    vim.cmd('MarkdownPreview')
    wait_for(function()
      return opened ~= nil
    end, 10000, 'vim.ui.open')
  end)
  vim.ui.open = orig
  assert(okay, err)
  local html = table.concat(vim.fn.readfile(opened), '\n')
  ok(html:find('<title>notes</title>', 1, true), 'title')
  ok(html:find('<em>markdown</em>', 1, true), 'body')
  ok(html:find('<base href="' .. vim.uri.from_fname(vim.fs.dirname(vim.api.nvim_buf_get_name(0))) .. '/">', 1, true), 'base href')
end)

-- Saving -----------------------------------------------------------------------

test('saving trims trailing whitespace, except in markdown', function()
  local dir = project('ws')
  vim.cmd.edit(dir .. '/a.txt')
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'foo  ', 'bar\t', 'baz' })
  vim.cmd('silent write')
  eq({ 'foo', 'bar', 'baz' }, vim.fn.readfile(dir .. '/a.txt'))
  vim.cmd.edit(dir .. '/notes.md')
  vim.cmd('silent write')
  ok(vim.fn.readfile(dir .. '/notes.md')[3]:match('  $'), 'markdown keeps the hard line break')
end)

test('autosave writes after a second and leaves the cursor line alone', function()
  local dir = project('autosave')
  vim.cmd.edit(dir .. '/b.txt')
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'one  ', 'two  ' })
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  vim.api.nvim_exec_autocmds('TextChanged', { buf = 0 })
  ok(vim.bo.modified, 'not saved immediately')
  wait_for(function()
    return not vim.bo.modified
  end, 3000, 'autosave')
  eq({ 'one', 'two  ' }, vim.fn.readfile(dir .. '/b.txt'))
end)

test('writing a #! script makes it executable', function()
  local dir = project('chmod')
  vim.cmd.edit(dir .. '/run')
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { '#!/usr/bin/env sh', 'echo hi' })
  vim.cmd('silent write')
  wait_for(function()
    return vim.uv.fs_access(dir .. '/run', 'X')
  end, 3000, 'chmod +x')
end)

test('netrw: :Lexplore is a 30-column tree on the left', function()
  vim.cmd('Lexplore')
  eq('netrw', vim.bo.filetype)
  eq(30, vim.api.nvim_win_get_width(0))
  eq(1, vim.fn.win_screenpos(0)[2], 'leftmost column')
  vim.cmd('Lexplore')
  eq(1, #vim.api.nvim_tabpage_list_wins(0))
end)

-- Real tools (optional) ------------------------------------------------------

local tools = vim.env.TEST_TOOLS_VENV
if not tools or tools == '' then
  skip('beancount language server and debugpy', 'set TEST_TOOLS_VENV, or run tests/run.sh --with-tools')
else
  local real_dir = project('real-tools')
  assert(vim.uv.fs_symlink(tools, real_dir .. '/.venv'))
  trust(real_dir)

  test('beancount LSP: diagnostics for a broken ledger', function()
    vim.cmd.edit(real_dir .. '/broken.beancount')
    local buf = vim.api.nvim_get_current_buf()
    wait_for(function()
      return #vim.lsp.get_clients({ bufnr = buf, name = 'beancount' }) == 1
    end, 10000, 'beancount client')
    wait_for(function()
      return #vim.diagnostic.get(buf) > 0
    end, 30000, 'diagnostics')
    local messages = vim.tbl_map(function(d)
      return d.message
    end, vim.diagnostic.get(buf))
    ok(table.concat(messages, '\n'):find('Expenses:Food', 1, true), vim.inspect(messages))
  end)

  test('beancount LSP: no balance errors for trades balanced at cost', function()
    -- Its own project, so the server checks this file and not broken.beancount.
    local dir = project('real-trades')
    assert(vim.uv.fs_symlink(tools, dir .. '/.venv'))
    trust(dir)
    local file = dir .. '/trades.beancount'
    vim.fn.writefile({
      '2026-01-01 open Assets:Broker',
      '2026-01-01 open Assets:Cash',
      '2026-01-01 open Expenses:Food',
      '',
      '2026-01-02 * "Buy"',
      '  Assets:Broker   13.698 GOOG {100.00 USD}',
      '  Assets:Cash    -1369.80 USD',
      '',
      '2026-01-03 * "Lunch"',
      '  Assets:Cash  -10 USD',
      '  Expenses:Food  10 USD',
      '  Expenses:Missing  1 USD',
    }, file)
    vim.cmd.edit(file)
    local buf = vim.api.nvim_get_current_buf()
    wait_for(function()
      return #vim.diagnostic.get(buf) > 0
    end, 30000, 'diagnostics')
    -- Beancount's own errors still show; the "Lunch" one proves the server ran.
    local messages = vim.tbl_map(function(d)
      return ('%d %s: %s'):format(d.lnum + 1, d.source, d.message)
    end, vim.diagnostic.get(buf))
    local all = table.concat(messages, '\n')
    ok(all:find('Expenses:Missing', 1, true), all)
    ok(not all:find('GOOG', 1, true), all)
    ok(not all:find('inference', 1, true), all)
  end)

  test('beancount LSP: semantic tokens are highlighted', function()
    vim.cmd.edit(real_dir .. '/main.beancount')
    local buf = vim.api.nvim_get_current_buf()
    local function types_at(row, col)
      return vim.tbl_map(function(t)
        return t.type
      end, vim.lsp.semantic_tokens.get_at_pos(buf, row, col) or {})
    end
    -- line 5: `2026-01-01 open Assets:Cash USD`
    wait_for(function()
      return #types_at(4, 0) > 0
    end, 20000, 'semantic tokens')
    ok(vim.tbl_contains(types_at(4, 0), 'number'), 'date: ' .. vim.inspect(types_at(4, 0)))
    ok(#types_at(4, 11) > 0, 'directive keyword')
    ok(#types_at(4, 28) > 0, 'currency')
    local client = vim.lsp.get_clients({ bufnr = buf, name = 'beancount' })[1]
    for _, type in ipairs(client.server_capabilities.semanticTokensProvider.legend.tokenTypes) do
      local hl = vim.api.nvim_get_hl(0, { name = '@lsp.type.' .. type, link = false })
      ok(next(hl) ~= nil, '@lsp.type.' .. type .. ' has no colors')
    end
  end)

  test('debugpy from the project venv: :Debug stops at a breakpoint', function()
    vim.fn.writefile({ 'x = 1', 'y = x + 1', 'print(y)' }, real_dir .. '/prog.py')
    vim.cmd.edit(real_dir .. '/prog.py')
    eq(2, vim.fn.exists(':Debug'))
    vim.api.nvim_win_set_cursor(0, { 2, 0 })
    vim.fn.maparg('<F9>', 'n', false, true).callback()
    vim.cmd('Debug')
    local dap = require('dap')
    wait_for(function()
      local session = dap.session()
      return session ~= nil and session.stopped_thread_id ~= nil
    end, 30000, 'stopped at the breakpoint')
    dap.terminate()
    wait_for(function()
      return dap.session() == nil
    end, 10000, 'session ended')
  end)
end

-- Summary ----------------------------------------------------------------------

print(('\n%d passed, %d failed, %d skipped'):format(passed, failed, skipped))
vim.fn.delete(tmp, 'rf')
vim.fn.delete(allowlist)
if failed > 0 then
  error(('%d check(s) failed'):format(failed), 0)
end
