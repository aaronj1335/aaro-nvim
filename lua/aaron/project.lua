--- Project-local tools.
---
--- Nothing in this config installs anything. Language tools (beancount,
--- debugpy, Python language servers) are used only when they're installed in
--- the virtual environment of the project that the current file belongs to,
--- and features that need a missing tool are not registered at all.
---
--- The project environment is the nearest `.venv/` or `venv/` directory that
--- contains a `pyvenv.cfg`, searching upward from the file's directory (from
--- `:pwd` for buffers that aren't files). A relative $UV_PROJECT_ENVIRONMENT is
--- checked first. The search stops after the first directory that contains
--- `.git` (the project boundary) and never looks at $HOME or above it, so a
--- catch-all `~/.venv` doesn't count as "installed in the project".
---
--- Running a venv's tools runs whatever the project ships, so an environment
--- counts only if the project directory is listed in trusted_directories.txt
--- (lua/aaron/trust.lua, same exact-path rule as `.nvim/`) and the venv, its
--- `bin/` and its `pyvenv.cfg` are owned by you (or root) and not writable by
--- group or others. Otherwise `env()` returns nil and says why, once per
--- project.

local M = {}

local uv = vim.uv
local bit = require('bit')

--- @class aaron.ProjectEnv
--- @field root string Project directory (the venv's parent).
--- @field venv string Virtualenv directory.
--- @field bin string Virtualenv `bin/` directory.
--- @field python string The venv's Python interpreter.

local function venv_names()
  local names = { '.venv', 'venv' }
  local uv_env = vim.env.UV_PROJECT_ENVIRONMENT
  if uv_env and uv_env ~= '' and not vim.startswith(uv_env, '/') and not uv_env:find('^~') then
    table.insert(names, 1, uv_env)
  end
  return names
end

--- The environment at `dir`, without the trust and ownership checks: use
--- `env()` to decide whether to run anything from it.
--- @param dir string
--- @return aaron.ProjectEnv?
function M.env_at(dir)
  for _, name in ipairs(venv_names()) do
    local venv = vim.fs.normalize(vim.fs.joinpath(dir, name))
    if uv.fs_stat(vim.fs.joinpath(venv, 'pyvenv.cfg')) then
      local bin = vim.fs.joinpath(venv, 'bin')
      return { root = dir, venv = venv, bin = bin, python = vim.fs.joinpath(bin, 'python') }
    end
  end
end

local WRITABLE_BY_OTHERS = tonumber('022', 8)

--- Why `env`'s tools must not run, or nil if they may.
--- @param env aaron.ProjectEnv
--- @return string?
function M.refusal(env)
  local trust = require('aaron.trust')
  local root = uv.fs_realpath(env.root)
  if not (root and trust.trusted()[root]) then
    return ('%s is not listed in %s'):format(env.root, trust.allowlist_file())
  end
  local uid = uv.getuid()
  for _, path in ipairs({ env.venv, env.bin, vim.fs.joinpath(env.venv, 'pyvenv.cfg') }) do
    local stat = uv.fs_stat(path)
    if not stat then
      return path .. ' is missing'
    end
    if stat.uid ~= uid and stat.uid ~= 0 then
      return path .. ' is owned by another user'
    end
    if bit.band(stat.mode, WRITABLE_BY_OTHERS) ~= 0 then
      return path .. ' is writable by group or others'
    end
  end
end

--- Refusals already reported, so each project's notice appears once.
--- @type table<string, true>
local reported = {}

--- @param env aaron.ProjectEnv
--- @return boolean
local function allowed(env)
  local why = M.refusal(env)
  if not why then
    return true
  end
  local msg = ('Not using %s: %s.'):format(env.venv, why)
  if not reported[msg] then
    reported[msg] = true
    vim.notify(msg, vim.log.levels.WARN)
  end
  return false
end

--- Directory a buffer's project search starts from.
--- @param buf integer
--- @return string
local function start_dir(buf)
  local name = vim.api.nvim_buf_get_name(buf)
  -- Skip URI-like names (term://, fugitive://, …) and buffers without a file.
  if name == '' or name:match('^%a[%w+.-]*://') then
    return vim.fn.getcwd()
  end
  return vim.fs.dirname(vim.fs.normalize(name))
end

--- The project environment for a buffer, or nil if it has none or it may not
--- be used (see the module comment).
--- @param buf? integer Defaults to the current buffer.
--- @return aaron.ProjectEnv?
function M.env(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  -- Compare resolved paths: on macOS /var and /tmp are symlinks, and a
  -- symlinked $HOME would otherwise never match and ~/.venv would count.
  local home = uv.os_homedir()
  home = home and (uv.fs_realpath(home) or home)
  local dir = start_dir(buf)
  dir = uv.fs_realpath(dir) or dir
  while dir and dir ~= '/' and dir ~= home do
    if home and vim.startswith(home, dir .. '/') then
      return nil -- an ancestor of $HOME
    end
    local env = M.env_at(dir)
    if env then
      return allowed(env) and env or nil
    end
    if uv.fs_stat(vim.fs.joinpath(dir, '.git')) then
      return nil -- project boundary
    end
    local parent = vim.fs.dirname(dir)
    if parent == dir then
      return nil
    end
    dir = parent
  end
end

--- Path of an executable in the environment's `bin/`, or nil.
--- @param env aaron.ProjectEnv?
--- @param name string
--- @return string?
function M.exe(env, name)
  if not env then
    return nil
  end
  local path = vim.fs.joinpath(env.bin, name)
  if uv.fs_access(path, 'X') then
    return path
  end
end

--- Whether a Python package (by import name) is installed in the environment.
--- @param env aaron.ProjectEnv?
--- @param module string
--- @return boolean
function M.has_module(env, module)
  if not env then
    return false
  end
  local pattern = vim.fs.joinpath(env.venv, 'lib', 'python*', 'site-packages', module)
  return #vim.fn.glob(pattern, true, true) > 0
end

--- Environment for processes that should run "inside" the venv.
--- @param env aaron.ProjectEnv
--- @return table<string,string>
function M.process_env(env)
  return {
    PATH = env.bin .. ':' .. (vim.env.PATH or ''),
    VIRTUAL_ENV = env.venv,
  }
end

--- An LSP `root_dir` function that activates a config only when `executable`
--- is installed in the buffer's project environment.
--- @param executable string
--- @return fun(bufnr: integer, on_dir: fun(root?: string))
function M.lsp_root(executable)
  return function(bufnr, on_dir)
    local env = M.env(bufnr)
    if env and M.exe(env, executable) then
      on_dir(env.root)
    end
  end
end

--- An LSP `cmd` function that runs `executable` (with `args`) from the project
--- environment found at the client's root. Refuses an environment that `env()`
--- would refuse, in case the root came from somewhere else.
--- @param executable string
--- @param args? string[]
--- @return fun(dispatchers: vim.lsp.rpc.Dispatchers, config: vim.lsp.ClientConfig): vim.lsp.rpc.PublicClient
function M.lsp_cmd(executable, args)
  return function(dispatchers, config)
    local env = assert(M.env_at(config.root_dir), 'no project environment at ' .. config.root_dir)
    local why = M.refusal(env)
    assert(not why, ('not using %s: %s'):format(env.venv, why))
    local exe = assert(M.exe(env, executable), executable .. ' is not installed in ' .. env.venv)
    local cmd = { exe }
    vim.list_extend(cmd, args or {})
    return vim.lsp.rpc.start(cmd, dispatchers, {
      cwd = config.cmd_cwd or config.root_dir,
      env = vim.tbl_extend('force', M.process_env(env), config.cmd_env or {}),
      detached = config.detached,
    })
  end
end

return M
