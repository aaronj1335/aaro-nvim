--- Reopen a project's windows and tabs.
---
--- When `nvim` starts with no file arguments (and no stdin) in a directory
--- that contains `.git`, `.hg` or `.venv`, it restores that directory's last
--- session, and saves it again on exit. Starting with files, anywhere else,
--- or to run a script neither restores nor saves, so `nvim somefile` in a
--- project leaves the saved session alone.
---
--- Sessions are kept in `stdpath('state')/sessions/`, one per directory
--- (resolved path). They are Vim scripts that this config writes; nothing
--- from the project itself is sourced.

local M = {}

local MARKERS = { '.git', '.hg', '.venv' }

--- The resolved path of `dir` if it is a project root, else nil.
--- @param dir string
--- @return string?
function M.root(dir)
  local real = vim.uv.fs_realpath(dir)
  if not real then
    return nil
  end
  for _, marker in ipairs(MARKERS) do
    if vim.uv.fs_stat(vim.fs.joinpath(real, marker)) then
      return real
    end
  end
end

--- Where the session for `root` is saved.
--- @param root string
--- @return string
function M.file(root)
  return vim.fs.joinpath(vim.fn.stdpath('state'), 'sessions', root:gsub('[/\\:]', '%%') .. '.vim')
end

--- @param file string
function M.save(file)
  vim.fn.mkdir(vim.fs.dirname(file), 'p')
  -- Not 'options' or 'globals': a session would otherwise pin settings
  -- that this config (or a trusted `.nvim/`) sets. Not 'blank', 'help' or
  -- 'terminal': windows that can't be meaningfully reopened.
  local saved = vim.o.sessionoptions
  vim.o.sessionoptions = 'buffers,curdir,folds,tabpages,winsize'
  local ok, err = pcall(vim.cmd.mksession, { vim.fn.fnameescape(file), bang = true })
  vim.o.sessionoptions = saved
  if not ok then
    vim.notify('Session not saved: ' .. err, vim.log.levels.WARN)
  end
end

--- Scripts (`nvim -l`, `nvim -es`) get no session.
--- @return boolean
local function batch()
  for _, arg in ipairs(vim.v.argv) do
    if arg == '-l' or arg == '-es' or arg == '-Es' then
      return true
    end
  end
  return false
end

--- Called once from init.lua, before startup finishes.
function M.setup()
  local root = M.root(vim.fn.getcwd())
  if not root or vim.fn.argc(-1) > 0 or batch() then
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
          M.save(file)
        end,
      })
    end,
  })
end

return M
