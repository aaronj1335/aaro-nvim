-- Directory-local config, VS Code "trusted folders" style: `.nvim/*.lua` in
-- the directory Neovim starts in runs (in name order) only if that directory
-- is listed in trusted_directories.txt, next to the config directory: one
-- absolute path per line, `#` comments. Nothing here writes that file.
--
-- Paths are compared after resolving symlinks and must match exactly: listing
-- a directory trusts neither its parents nor its subdirectories. Trust is by
-- path, not content. The same list gates project virtualenv tools
-- (lua/aaron/project.lua).

local M = {}

function M.allowlist_file()
  return vim.fs.joinpath(vim.fs.dirname(vim.fn.stdpath('config')), 'trusted_directories.txt')
end

local function realpath(path)
  return vim.uv.fs_realpath(vim.fs.normalize(path))
end

-- Listed paths that exist, resolved.
function M.trusted()
  local out = {}
  local file = M.allowlist_file()
  if vim.uv.fs_stat(file) then
    for _, line in ipairs(vim.fn.readfile(file)) do
      line = vim.trim(line)
      local real = line ~= '' and not vim.startswith(line, '#') and realpath(line)
      if real then
        out[real] = true
      end
    end
  end
  return out
end

-- Returns whether `dir/.nvim/` ran. An untrusted one gets a notice instead.
function M.load(dir)
  local root = realpath(dir)
  local config = root and vim.fs.joinpath(root, '.nvim')
  if not config or vim.fn.isdirectory(config) == 0 then
    return false
  end
  if not M.trusted()[root] then
    vim.notify(
      ('Not running %s/: %s is not listed in %s.'):format(config, root, M.allowlist_file()),
      vim.log.levels.WARN
    )
    return false
  end
  local files = {}
  for name, type in vim.fs.dir(config) do
    if (type == 'file' or type == 'link') and name:match('%.lua$') then
      files[#files + 1] = vim.fs.joinpath(config, name)
    end
  end
  table.sort(files)
  for _, file in ipairs(files) do
    local ok, err = pcall(dofile, file)
    if not ok then
      vim.notify(('Error in %s:\n%s'):format(file, err), vim.log.levels.ERROR)
    end
  end
  return true
end

return M
