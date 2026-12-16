local M = {}

-- vim.g.beancount_main (relative to the project root), else `fallback`.
function M.main_file(root, fallback)
  local main = vim.g.beancount_main
  if not main or main == '' then
    return fallback
  end
  main = vim.fs.normalize(main)
  return vim.startswith(main, '/') and main or vim.fs.joinpath(root, main)
end

return M
