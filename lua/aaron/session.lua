-- Starting `nvim` with no files (and no stdin) in a directory with `.git`,
-- `.hg` or `.venv` restores that directory's last session and saves it again
-- on exit. Starting with files, anywhere else, or to run a script neither
-- restores nor saves. Sessions are scripts this config writes, kept in
-- stdpath('state'); nothing from the project is sourced.

local M = {}

function M.file(root)
  return vim.fs.joinpath(vim.fn.stdpath('state'), 'sessions', root:gsub('[/\\:]', '%%') .. '.vim')
end

function M.setup()
  -- Not 'options' or 'globals': a session would otherwise pin settings that
  -- this config (or a trusted `.nvim/`) sets. Not 'blank', 'help' or
  -- 'terminal': windows that can't be meaningfully reopened.
  vim.o.sessionoptions = 'buffers,curdir,folds,tabpages,winsize'

  local root = vim.uv.fs_realpath(vim.fn.getcwd())
  local project = root
    and vim.iter({ '.git', '.hg', '.venv' }):any(function(marker)
      return vim.uv.fs_stat(vim.fs.joinpath(root, marker)) ~= nil
    end)
  -- `nvim -l` and `nvim -es` run VimEnter too.
  local script = vim.iter(vim.v.argv):any(function(arg)
    return arg == '-l' or arg == '-es' or arg == '-Es'
  end)
  if not project or vim.fn.argc(-1) > 0 or script then
    return
  end

  local file = M.file(root)
  local group = vim.api.nvim_create_augroup('aaron.session', { clear = true })
  local stdin = false
  vim.api.nvim_create_autocmd('StdinReadPre', {
    group = group,
    once = true,
    callback = function()
      stdin = true
    end,
  })
  vim.api.nvim_create_autocmd('VimEnter', {
    group = group,
    once = true,
    -- So the restored buffers get their BufRead/FileType autocommands
    -- (filetype, LSP, cursor position).
    nested = true,
    callback = function()
      if stdin then
        return
      end
      if vim.uv.fs_stat(file) then
        local ok, err = pcall(vim.cmd.source, vim.fn.fnameescape(file))
        if not ok then
          vim.notify('Session not restored: ' .. err, vim.log.levels.WARN)
        end
      end
      vim.api.nvim_create_autocmd('VimLeavePre', {
        group = group,
        callback = function()
          vim.fn.mkdir(vim.fs.dirname(file), 'p')
          local ok, err = pcall(vim.cmd.mksession, { vim.fn.fnameescape(file), bang = true })
          if not ok then
            vim.notify('Session not saved: ' .. err, vim.log.levels.WARN)
          end
        end,
      })
    end,
  })
end

return M
