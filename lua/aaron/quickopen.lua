-- Cmd-P Quick Open and the pickers the palette uses, all fzf-lua (its
-- "global" picker: files, `$` buffers, `@` and `#` symbols), with recently
-- opened files first among equally good matches. They need the fzf binary.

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

-- M.recent(), written whenever a file picker opens.
local recent_file

function M.setup()
  if not M.has_fzf() then
    return
  end
  recent_file = vim.fn.tempname()
  -- fzf-lua runs `fd <fd_opts>` or `rg <rg_opts>` (it prefers fd) and adds
  -- flags such as --hidden right after the program's name, so the pipe that
  -- puts recent files first goes at the end of the options.
  local recent_first = ([[ | awk -v r=%s 'BEGIN { while ((getline l < r) > 0) { print l; s[l] = 1 } } !($0 in s)']]):format(
    vim.fn.shellescape(recent_file)
  )
  local files = {
    -- --no-require-git: honor .gitignore outside a git repo too, so caches
    -- that ignore themselves (.ruff_cache, .pytest_cache) stay hidden.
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
