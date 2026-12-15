-- Cmd-P Quick Open and the pickers the palette uses: fzf-lua when the fzf
-- binary is installed (its "global" picker: files, `$` buffers, `@` and `#`
-- symbols), else Neovim's :find with fuzzy matching. Either way recently
-- opened files come first among equally good matches.

local M = {}

local fzf_ok
function M.has_fzf()
  if fzf_ok == nil then
    fzf_ok = vim.fn.executable('fzf') == 1 and (pcall(require, 'fzf-lua'))
  end
  return fzf_ok
end

-- Readable files under the cwd as relative paths, most recently used first:
-- this session's buffers, then the oldfiles 'shada' kept from earlier ones.
function M.recent()
  local bufs = vim.fn.getbufinfo()
  table.sort(bufs, function(a, b)
    -- lastused counts whole seconds.
    if a.lastused ~= b.lastused then
      return a.lastused > b.lastused
    end
    return a.bufnr > b.bufnr
  end)
  local names = vim.tbl_map(function(b)
    return b.name
  end, bufs)
  local cwd = vim.fn.getcwd()
  local seen, recent = {}, {}
  for _, name in ipairs(vim.list_extend(names, vim.v.oldfiles)) do
    local rel = vim.fs.relpath(cwd, vim.fs.normalize(name))
    if
      rel
      and not seen[rel]
      -- The fzf file list is one path per line.
      and not rel:find('\n', 1, true)
      and not ('/' .. rel):find('/.git/', 1, true)
      and vim.fn.filereadable(rel) == 1
    then
      seen[rel] = true
      recent[#recent + 1] = rel
    end
  end
  return recent
end

-- Built-in fallback ----------------------------------------------------------

-- { recent, rest } project files, listed once per command line.
local files_cache

function M.list_files()
  -- --no-require-git: honor .gitignore outside a git repo too, so caches that
  -- ignore themselves (.ruff_cache, .pytest_cache) stay hidden everywhere.
  local cmd = vim.fn.executable('rg') == 1 and { 'rg', '--files', '--hidden', '--no-require-git', '--glob', '!.git' }
    or vim.fn.executable('fd') == 1 and { 'fd', '--type', 'f', '--hidden', '--no-require-git', '--exclude', '.git' }
    or vim.fn.executable('git') == 1 and { 'git', 'ls-files', '--cached', '--others', '--exclude-standard' }
  local res = cmd and vim.system(cmd, { text = true }):wait(5000)
  if res and res.code == 0 then
    return vim.split(res.stdout, '\n', { trimempty = true })
  end
  local ignored = { ['.git'] = true, ['.venv'] = true, node_modules = true, __pycache__ = true }
  local files = {}
  for name, type in vim.fs.dir('.', {
    depth = 20,
    skip = function(dir)
      return not ignored[vim.fs.basename(dir)]
    end,
  }) do
    if type == 'file' then
      files[#files + 1] = name
    end
  end
  return files
end

-- 'findfunc'
function M.find(arg)
  files_cache = files_cache or { require('aaron.mru').partition(M.list_files(), M.recent()) }
  local recent, rest = files_cache[1], files_cache[2]
  if arg == '' then
    return vim.list_extend(vim.list_slice(recent), rest)
  end
  return vim.list_extend(vim.fn.matchfuzzy(recent, arg), vim.fn.matchfuzzy(rest, arg))
end

local function is_find(cmdline)
  return cmdline:match('^%s*find?!?%s') ~= nil
end

local function setup_fallback(group)
  vim.o.findfunc = "v:lua.require'aaron.quickopen'.find"
  vim.o.wildmode = 'noselect:lastused,full'
  vim.o.wildoptions = 'pum,fuzzy'

  -- Complete as you type for :find and :buffer (the Quick Open fallbacks).
  vim.api.nvim_create_autocmd('CmdlineChanged', {
    group = group,
    pattern = ':',
    callback = function()
      local line = vim.fn.getcmdline()
      if is_find(line) or line:match('^%s*b%a*!?%s') then
        vim.fn.wildtrigger()
      end
    end,
  })
  -- <CR> on `:find foo` opens the best match even if none was selected.
  vim.api.nvim_create_autocmd('CmdlineLeavePre', {
    group = group,
    pattern = ':',
    callback = function()
      local info = vim.fn.cmdcomplete_info()
      if is_find(vim.fn.getcmdline()) and info.selected == -1 and #(info.matches or {}) > 0 then
        vim.fn.setcmdline('find ' .. vim.fn.fnameescape(info.matches[1]))
      end
    end,
  })
end

-- Setup and pickers ----------------------------------------------------------

-- M.recent(), written whenever a file picker opens.
local recent_file

function M.setup()
  local group = vim.api.nvim_create_augroup('aaron.quickopen', { clear = true })
  vim.api.nvim_create_autocmd('CmdlineEnter', {
    group = group,
    pattern = ':',
    callback = function()
      files_cache = nil
    end,
  })
  if not M.has_fzf() then
    return setup_fallback(group)
  end
  recent_file = vim.fn.tempname()
  -- fzf-lua runs `fd <fd_opts>` or `rg <rg_opts>` (it prefers fd) and adds
  -- flags such as --hidden right after the program's name, so the pipe that
  -- puts recent files first goes at the end of the options.
  local recent_first = ([[ | awk -v r=%s 'BEGIN { while ((getline l < r) > 0) { print l; s[l] = 1 } } !($0 in s)']]):format(
    vim.fn.shellescape(recent_file)
  )
  local files = {
    -- --no-require-git: see M.list_files.
    rg_opts = [[--color=never --files --no-require-git -g "!.git" -g "!.jj"]] .. recent_first,
    fd_opts = [[--color=never --type f --type l --no-require-git --exclude .git --exclude .jj]] .. recent_first,
    formatter = 'path.filename_first',
    -- Ties in fzf's score keep the recent-first order instead of going to the
    -- shorter line. Not `pathname`: fzf sees `name.ext<Tab>dir`.
    fzf_opts = { ['--tiebreak'] = 'index' },
  }
  require('fzf-lua').setup({
    defaults = { file_icons = false, git_icons = false },
    files = files,
    -- `global` copied the files defaults when fzf-lua loaded.
    global = files,
    -- Callers order their lists (the palette puts recent commands first).
    ui_select = { fzf_opts = { ['--tiebreak'] = 'index' } },
  })
end

-- Every picker starts from the editor window, so from the file tree or the
-- outline it opens files and lists symbols there, not in the sidebar.
local function picker(fzf, fallback)
  return function()
    require('aaron.editors').focus_editor()
    if not M.has_fzf() then
      return fallback()
    end
    if recent_file and (fzf == 'files' or fzf == 'global') then
      vim.fn.writefile(M.recent(), recent_file)
    end
    require('fzf-lua')[fzf]()
  end
end

local function feed(keys)
  return function()
    vim.api.nvim_feedkeys(keys, 'n', false)
  end
end

M.open = picker('global', feed(':find '))
M.files = picker('files', feed(':find '))
M.buffers = picker('buffers', feed(':buffer '))
M.live_grep = picker('live_grep', function()
  vim.ui.input({ prompt = 'Search in files: ' }, function(query)
    if not query or query == '' then
      return
    end
    -- Neovim's default 'grepprg' is ripgrep when it's installed.
    if vim.fn.executable('rg') == 1 then
      vim.cmd('silent grep! ' .. vim.fn.shellescape(query))
    else
      vim.cmd('silent! vimgrep /' .. vim.fn.escape(query, '/') .. '/gj **')
    end
    vim.cmd('botright copen')
  end)
end)
M.document_symbols = picker('lsp_document_symbols', function()
  vim.lsp.buf.document_symbol()
end)
M.workspace_symbols = picker('lsp_live_workspace_symbols', function()
  vim.lsp.buf.workspace_symbol()
end)
M.diagnostics = picker('diagnostics_document', function()
  vim.diagnostic.setloclist()
end)

return M
