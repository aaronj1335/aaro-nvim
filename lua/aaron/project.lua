-- Language tools (beancount, debugpy, Python language servers) run only from
-- the virtualenv of the project the current file belongs to: the nearest
-- `.venv/` or `venv/` with a `pyvenv.cfg`, searching up from the file's
-- directory (`:pwd` for buffers that aren't files). The search stops at the
-- first directory with `.git` and never reaches $HOME, so a catch-all
-- `~/.venv` doesn't count as installed in the project.
--
-- Running a venv's tools runs whatever the project ships, so an environment
-- counts only if its project directory is listed in trusted_directories.txt
-- (lua/aaron/trust.lua) and the venv, its `bin/` and its `pyvenv.cfg` are
-- owned by you (or root) and not writable by group or others.

local M = {}

local bit = require('bit')

local function env_at(dir)
  for _, name in ipairs({ '.venv', 'venv' }) do
    local venv = vim.fs.joinpath(dir, name)
    if vim.uv.fs_stat(vim.fs.joinpath(venv, 'pyvenv.cfg')) then
      local bin = vim.fs.joinpath(venv, 'bin')
      return { root = dir, venv = venv, bin = bin, python = vim.fs.joinpath(bin, 'python') }
    end
  end
end

local WRITABLE_BY_OTHERS = tonumber('022', 8)

-- Why `env`'s tools must not run, or nil if they may.
local function refusal(env)
  local trust = require('aaron.trust')
  local root = vim.uv.fs_realpath(env.root)
  if not (root and trust.trusted()[root]) then
    return ('%s is not listed in %s'):format(env.root, trust.allowlist_file())
  end
  for _, path in ipairs({ env.venv, env.bin, vim.fs.joinpath(env.venv, 'pyvenv.cfg') }) do
    local stat = vim.uv.fs_stat(path)
    if not stat then
      return path .. ' is missing'
    elseif stat.uid ~= vim.uv.getuid() and stat.uid ~= 0 then
      return path .. ' is owned by another user'
    elseif bit.band(stat.mode, WRITABLE_BY_OTHERS) ~= 0 then
      return path .. ' is writable by group or others'
    end
  end
end

-- Each refusal is reported once.
local reported = {}

function M.env(buf)
  local name = vim.api.nvim_buf_get_name(buf or 0)
  local dir = vim.fn.getcwd()
  -- Not for URI-like names (term://, fugitive://, …).
  if name ~= '' and not name:match('^%a[%w+.-]*://') then
    dir = vim.fs.dirname(vim.fs.normalize(name))
  end
  -- Compare resolved paths: on macOS /var and /tmp are symlinks, and a
  -- symlinked $HOME would otherwise never match and ~/.venv would count.
  dir = vim.uv.fs_realpath(dir) or dir
  local home = vim.uv.os_homedir()
  home = home and (vim.uv.fs_realpath(home) or home)
  while dir ~= '/' and dir ~= home do
    if home and vim.startswith(home, dir .. '/') then
      return nil -- an ancestor of $HOME
    end
    local env = env_at(dir)
    if env then
      local why = refusal(env)
      local msg = why and ('Not using %s: %s.'):format(env.venv, why)
      if msg and not reported[msg] then
        reported[msg] = true
        vim.notify(msg, vim.log.levels.WARN)
      end
      return not why and env or nil
    end
    if vim.uv.fs_stat(vim.fs.joinpath(dir, '.git')) then
      return nil -- project boundary
    end
    local parent = vim.fs.dirname(dir)
    if parent == dir then
      return nil
    end
    dir = parent
  end
end

function M.exe(env, name)
  local path = env and vim.fs.joinpath(env.bin, name)
  return path and vim.uv.fs_access(path, 'X') and path or nil
end

-- `module` is an import name: a directory in the venv's site-packages.
function M.has_module(env, module)
  local pattern = env and vim.fs.joinpath(env.venv, 'lib', 'python*', 'site-packages', module)
  return pattern ~= nil and #vim.fn.glob(pattern, true, true) > 0
end

function M.process_env(env)
  return { PATH = env.bin .. ':' .. (vim.env.PATH or ''), VIRTUAL_ENV = env.venv }
end

-- An LSP `root_dir` that starts the server only when `executable` is
-- installed in the buffer's project environment.
function M.lsp_root(executable)
  return function(bufnr, on_dir)
    local env = M.env(bufnr)
    if M.exe(env, executable) then
      on_dir(env.root)
    end
  end
end

-- An LSP `cmd` that runs `executable` from the environment at the client's
-- root, refusing it as env() would in case the root came from elsewhere.
function M.lsp_cmd(executable, args)
  return function(dispatchers, config)
    local env = assert(env_at(config.root_dir), 'no project environment at ' .. config.root_dir)
    local why = refusal(env)
    assert(not why, ('not using %s: %s'):format(env.venv, why))
    local exe = assert(M.exe(env, executable), executable .. ' is not installed in ' .. env.venv)
    return vim.lsp.rpc.start({ exe, unpack(args or {}) }, dispatchers, {
      cwd = config.cmd_cwd or config.root_dir,
      env = vim.tbl_extend('force', M.process_env(env), config.cmd_env or {}),
      detached = config.detached,
    })
  end
end

return M
