-- Cmd-P Quick Open and the pickers the palette uses, all fzf-lua (its
-- "global" picker: files, `$` buffers, `@` and `#` symbols), with recently
-- opened files first and remaining source files shortest-path-first. They need
-- the fzf binary.

local M = {}

local EXCLUDED_DIRS = {
  '.git',
  '.jj',
  '.venv',
  'venv',
  '__pycache__',
  '.pytest_cache',
  '.ruff_cache',
  '.mypy_cache',
  '.tox',
  'node_modules',
}

local BINARY_EXTS = {
  'pyc',
  'pyo',
  'pyd',
  'so',
  'dylib',
  'dll',
  'exe',
  'o',
  'a',
  'class',
  'jar',
  'wasm',
  'png',
  'jpg',
  'jpeg',
  'gif',
  'webp',
  'ico',
  'bmp',
  'tif',
  'tiff',
  'pdf',
  'zip',
  'tar',
  'gz',
  'tgz',
  'bz2',
  'xz',
  '7z',
  'rar',
  'whl',
  'egg',
  'db',
  'sqlite',
  'sqlite3',
  'bin',
  'dat',
  'pkl',
  'pickle',
  'parquet',
  'npy',
  'npz',
  'ttf',
  'otf',
  'woff',
  'woff2',
  'eot',
  'mp3',
  'mp4',
  'm4a',
  'mov',
  'avi',
  'mkv',
  'wav',
  'flac',
  'xls',
  'xlsx',
  'doc',
  'docx',
  'ppt',
  'pptx',
}

local BINARY_EXT_SET = {}
for _, ext in ipairs(BINARY_EXTS) do
  BINARY_EXT_SET[ext] = true
end

local function is_excluded(rel)
  local padded = '/' .. rel .. '/'
  for _, dir in ipairs(EXCLUDED_DIRS) do
    if padded:find('/' .. dir .. '/', 1, true) then
      return true
    end
  end
  if rel == '.DS_Store' or rel:sub(-10) == '/.DS_Store' then
    return true
  end
  local ext = rel:match('%.([^./]+)$')
  return ext ~= nil and BINARY_EXT_SET[ext:lower()] == true
end

function M.has_fzf()
  return vim.fn.executable('fzf') == 1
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
      and not is_excluded(rel)
      and vim.fn.filereadable(rel) == 1
    then
      seen[rel] = true
      recent[#recent + 1] = rel
    end
  end
  return recent
end

-- M.recent(), written whenever a file picker opens.
local recent_file

local function rank_pipe(recent_path)
  local dirs_re = table.concat(
    vim.tbl_map(function(d)
      return (d:gsub('%.', '\\.'))
    end, EXCLUDED_DIRS),
    '|'
  )
  local exts_re = table.concat(BINARY_EXTS, '|')
  -- Recent files stay in MRU order (bucket 0); remaining source files are
  -- filtered and sorted shortest-path-first (bucket 1) so --tiebreak=index
  -- keeps both without losing fzf's default shortest-path preference.
  local script = table.concat({
    'BEGIN { while ((getline l < r) > 0) { if (!(l in s)) { s[l] = 1; print "0 " (++i) " " l } } }',
    '{ sub(/^\\.\\//, "") }',
    '$0 == "" || ($0 in s) { next }',
    '/(^|\\/)(' .. dirs_re .. ')\\// || /(^|\\/)\\.DS_Store$/ || tolower($0) ~ /\\.(' .. exts_re .. ')$/ { next }',
    '{ print "1 " length($0) " " $0 }',
  }, ' ')
  return (" | awk -v r=%s %s | LC_ALL=C sort -t' ' -k1,1n -k2,2n -k3 | cut -d' ' -f3-"):format(
    vim.fn.shellescape(recent_path),
    vim.fn.shellescape(script)
  )
end

-- Used when neither fd nor rg is installed; fzf-lua's default `find` ignores
-- .gitignore and would walk .venv.
function M.fallback_cmd(recent_path)
  local prune = table.concat(
    vim.tbl_map(function(d)
      return '-name ' .. d
    end, EXCLUDED_DIRS),
    ' -o '
  )
  local git = 'git -c core.quotepath=false ls-files --cached --others --exclude-standard'
  local find = ('find . \\( %s \\) -prune -o \\( -type f -o -type l \\) -print'):format(prune)
  return ('(command -v git >/dev/null 2>&1 && git rev-parse --is-inside-work-tree >/dev/null 2>&1 && %s || %s)%s'):format(
    git,
    find,
    rank_pipe(recent_path or recent_file)
  )
end

function M.setup()
  if not M.has_fzf() then
    return
  end
  recent_file = vim.fn.tempname()
  -- fzf-lua runs `fd <fd_opts>` or `rg <rg_opts>` (it prefers fd) and adds
  -- flags such as --hidden right after the program's name, so the ranking pipe
  -- goes at the end of the options.
  local pipe = rank_pipe(recent_file)
  local rg_excludes = table.concat(
    vim.tbl_map(function(d)
      return ('-g "!%s"'):format(d)
    end, EXCLUDED_DIRS),
    ' '
  )
  local fd_excludes = table.concat(
    vim.tbl_map(function(d)
      return '--exclude ' .. d
    end, EXCLUDED_DIRS),
    ' '
  )
  local files = {
    -- --no-require-git: honor .gitignore outside a git repo too, so caches
    -- that ignore themselves (.ruff_cache, .pytest_cache) stay hidden.
    rg_opts = ('--color=never --files --no-require-git %s%s'):format(rg_excludes, pipe),
    fd_opts = ('--color=never --type f --type l --no-require-git %s%s'):format(fd_excludes, pipe),
    -- Ties in fzf's score keep the pipeline's order: recent files first, then
    -- remaining source files shortest-path-first.
    fzf_opts = { ['--tiebreak'] = 'index' },
  }
  if vim.fn.executable('fdfind') == 0 and vim.fn.executable('fd') == 0 and vim.fn.executable('rg') == 0 then
    -- raw_cmd prevents fzf-lua's toggle_cmd_flag from rewriting the shell command.
    files.raw_cmd = M.fallback_cmd(recent_file)
  end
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
local function picker(name)
  return function()
    if not M.has_fzf() then
      return vim.notify('Quick Open needs fzf on PATH', vim.log.levels.ERROR)
    end
    require('aaron.editors').focus_editor()
    if recent_file and (name == 'files' or name == 'global') then
      vim.fn.writefile(M.recent(), recent_file)
    end
    require('fzf-lua')[name]()
  end
end

M.open = picker('global')
M.files = picker('files')
M.buffers = picker('buffers')
M.live_grep = picker('live_grep')
M.document_symbols = picker('lsp_document_symbols')
M.workspace_symbols = picker('lsp_live_workspace_symbols')
M.diagnostics = picker('diagnostics_document')

return M
