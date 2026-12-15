--- Cmd-P Quick Open and the pickers the palette uses.
---
--- With the `fzf` binary installed, this is fzf-lua's "global" picker, which
--- behaves like VS Code's Quick Open: plain text finds files, `$` buffers,
--- `@` symbols in the current buffer, `#` workspace symbols. fzf-lua is also
--- the vim.ui.select UI.
---
--- Without fzf, nothing breaks: Quick Open falls back to Neovim's own `:find`
--- with fuzzy matching and a completion popup as you type, `$`/`@` become
--- separate palette entries, and vim.ui.select is the built-in list.
---
--- Either way it remembers what you opened, like VS Code's Quick Open
--- history: with fzf, recently opened files win among matches that score the
--- same (so the file you picked for `main` last time comes first for `main`
--- again); without it, recently opened matches are listed before the rest.
---
--- Every picker starts from the editor window (lua/aaron/editors.lua), so
--- invoked from the file tree or outline it opens files and lists symbols
--- there, not in the sidebar.

local M = {}

--- @type boolean?
local fzf_ok

--- Whether fzf-lua can be used (the plugin is installed and `fzf` is on PATH).
--- @return boolean
function M.has_fzf()
  if fzf_ok == nil then
    fzf_ok = vim.fn.executable('fzf') == 1 and (pcall(require, 'fzf-lua'))
  end
  return fzf_ok
end

-- Recently opened files --------------------------------------------------------

local mru = require('aaron.mru')

--- When each file was last entered this session (full path -> tick).
--- Buffers' own `lastused` only counts whole seconds.
--- @type table<string, integer>
local entered = {}
local tick = 0

--- Readable files under the cwd, most recently opened first, as paths
--- relative to the cwd: this session's files, then 'shada''s oldfiles (from
--- earlier sessions; Neovim doesn't update them as you go).
--- @return string[]
function M.recent()
  local names = vim.tbl_keys(entered)
  table.sort(names, function(a, b)
    return entered[a] > entered[b]
  end)
  vim.list_extend(names, vim.v.oldfiles)

  local cwd = vim.fn.getcwd()
  local seen, recent = {}, {}
  for _, name in ipairs(names) do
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

local function track_history(group)
  vim.api.nvim_create_autocmd('BufEnter', {
    group = group,
    callback = function(ev)
      if vim.bo[ev.buf].buftype == '' and ev.file ~= '' then
        tick = tick + 1
        entered[vim.api.nvim_buf_get_name(ev.buf)] = tick
      end
    end,
  })
end

-- Built-in fallback ----------------------------------------------------------

--- Project files, split into M.recent() (in that order) and the rest.
--- @type { recent: string[], rest: string[] }?
local files_cache

--- The fallback's file list for the current directory, relative paths.
--- @return string[]
function M.list_files()
  local cmd
  -- --no-require-git: honor .gitignore outside a git repo too, so caches that
  -- ignore themselves (.ruff_cache, .pytest_cache) stay hidden everywhere.
  if vim.fn.executable('rg') == 1 then
    cmd = { 'rg', '--files', '--hidden', '--no-require-git', '--glob', '!.git' }
  elseif vim.fn.executable('fd') == 1 then
    cmd = { 'fd', '--type', 'f', '--hidden', '--no-require-git', '--exclude', '.git' }
  elseif vim.fn.executable('git') == 1 and vim.fs.root(0, '.git') then
    cmd = { 'git', 'ls-files', '--cached', '--others', '--exclude-standard' }
  end
  if cmd then
    local res = vim.system(cmd, { text = true, cwd = vim.fn.getcwd() }):wait(5000)
    if res.code == 0 then
      return vim.split(res.stdout, '\n', { trimempty = true })
    end
  end
  local skip = { ['.git'] = true, ['.venv'] = true, node_modules = true, __pycache__ = true }
  local files = {}
  for name, type in vim.fs.dir('.', {
    depth = 20,
    skip = function(dir)
      return not skip[vim.fs.basename(dir)]
    end,
  }) do
    if type == 'file' then
      files[#files + 1] = name
    end
  end
  return files
end

--- 'findfunc': fuzzy-match project files (cached while the cmdline is open),
--- recently opened matches first.
--- @param arg string
--- @return string[]
function M.find(arg)
  if not files_cache then
    local recent, rest = mru.partition(M.list_files(), M.recent())
    files_cache = { recent = recent, rest = rest }
  end
  if arg == '' then
    return vim.list_extend(vim.list_slice(files_cache.recent), files_cache.rest)
  end
  return vim.list_extend(vim.fn.matchfuzzy(files_cache.recent, arg), vim.fn.matchfuzzy(files_cache.rest, arg))
end

local function is_find(cmdline)
  return cmdline:match('^%s*fin?d?!?%s') ~= nil
end

local function setup_fallback(group)
  _G.AaronFind = M.find
  vim.o.findfunc = 'v:lua.AaronFind'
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

-- fzf-lua's own options plus --no-require-git (see M.list_files).
local fzf_list_opts = {
  rg_opts = [[--color=never --files --no-require-git -g "!.git" -g "!.jj"]],
  fd_opts = [[--color=never --type f --type l --no-require-git --exclude .git --exclude .jj]],
}

--- @type string?
local recent_file

--- fzf-lua options for the file pickers that list M.recent() first and break
--- ties in fzf's score by that order instead of by length.
--- @return table
function M.fzf_file_opts()
  recent_file = recent_file or vim.fn.tempname()
  vim.fn.writefile(M.recent(), recent_file)
  -- fzf-lua runs `fd <fd_opts>` or `rg <rg_opts>` (it prefers fd) and adds
  -- flags such as --hidden right after the program's name, so the pipe goes
  -- at the end of the options.
  local awk = ([[ | awk -v r=%s 'BEGIN { while ((getline l < r) > 0) { print l; s[l] = 1 } } !($0 in s)']]):format(
    vim.fn.shellescape(recent_file)
  )
  return {
    fd_opts = fzf_list_opts.fd_opts .. awk,
    rg_opts = fzf_list_opts.rg_opts .. awk,
    -- Not `pathname`: fzf sees `name.ext<Tab>dir` (path.filename_first).
    fzf_opts = { ['--tiebreak'] = 'index' },
  }
end

function M.setup()
  local group = vim.api.nvim_create_augroup('aaron.quickopen', { clear = true })
  track_history(group)
  vim.api.nvim_create_autocmd('CmdlineEnter', {
    group = group,
    pattern = ':',
    callback = function()
      files_cache = nil
    end,
  })
  if M.has_fzf() then
    -- `global` copies the files defaults when fzf-lua loads, so it needs its
    -- own copy.
    local files = vim.tbl_extend('force', fzf_list_opts, { formatter = 'path.filename_first' })
    require('fzf-lua').setup({
      defaults = { file_icons = false, git_icons = false },
      files = files,
      global = files,
      -- Callers order their lists (the palette puts recent commands first),
      -- so ties keep that order instead of going to the shortest entry.
      ui_select = { fzf_opts = { ['--tiebreak'] = 'index' } },
    })
  else
    setup_fallback(group)
  end
end

--- Cmd-P.
function M.open()
  require('aaron.editors').focus_editor()
  if M.has_fzf() then
    require('fzf-lua').global(M.fzf_file_opts())
  else
    vim.api.nvim_feedkeys(':find ', 'n', false)
  end
end

function M.files()
  require('aaron.editors').focus_editor()
  if M.has_fzf() then
    require('fzf-lua').files(M.fzf_file_opts())
  else
    vim.api.nvim_feedkeys(':find ', 'n', false)
  end
end

function M.buffers()
  require('aaron.editors').focus_editor()
  if M.has_fzf() then
    require('fzf-lua').buffers()
  else
    vim.api.nvim_feedkeys(':buffer ', 'n', false)
  end
end

function M.live_grep()
  require('aaron.editors').focus_editor()
  if M.has_fzf() then
    require('fzf-lua').live_grep()
    return
  end
  vim.ui.input({ prompt = 'Search in files: ' }, function(query)
    if not query or query == '' then
      return
    end
    if vim.fn.executable('rg') == 1 then
      -- Neovim's default 'grepprg' is ripgrep when it's installed.
      vim.cmd('silent grep! ' .. vim.fn.shellescape(query))
    else
      vim.cmd('silent! vimgrep /' .. vim.fn.escape(query, '/') .. '/gj **')
    end
    vim.cmd('botright copen')
  end)
end

function M.document_symbols()
  require('aaron.editors').focus_editor()
  if M.has_fzf() then
    require('fzf-lua').lsp_document_symbols()
  else
    vim.lsp.buf.document_symbol()
  end
end

function M.workspace_symbols()
  require('aaron.editors').focus_editor()
  if M.has_fzf() then
    require('fzf-lua').lsp_live_workspace_symbols()
  else
    vim.lsp.buf.workspace_symbol()
  end
end

function M.diagnostics()
  require('aaron.editors').focus_editor()
  if M.has_fzf() then
    require('fzf-lua').diagnostics_document()
  else
    vim.diagnostic.setloclist()
  end
end

return M
