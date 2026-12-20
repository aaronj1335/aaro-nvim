-- :MarkdownPreview: render the buffer with pandoc (GitHub-flavored markdown,
-- standalone HTML) into the cache directory and open it in the browser.

local M = {}

function M.preview()
  local file = vim.api.nvim_buf_get_name(0)
  local name = file ~= '' and vim.fn.fnamemodify(file, ':t:r') or 'untitled'
  local dir = file ~= '' and vim.fs.dirname(file) or vim.fn.getcwd()
  local out_dir = vim.fs.joinpath(vim.fn.stdpath('cache'), 'markdown-preview')
  vim.fs.mkdir(out_dir, { parents = true })
  local html = vim.fs.joinpath(out_dir, name .. '.html')
  -- The page lives in the cache directory; a <base> makes relative links and
  -- images resolve against the markdown file's directory.
  local base = ('<base href="%s/">'):format(vim.uri.from_fname(dir))
  vim.system({
    'pandoc',
    '--from=gfm',
    '--standalone',
    '--metadata=pagetitle=' .. name,
    '--variable=header-includes:' .. base,
    '--output=' .. html,
  }, {
    stdin = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n') .. '\n',
    cwd = dir,
    text = true,
  }, vim.schedule_wrap(function(res)
    if res.code ~= 0 then
      return vim.notify('pandoc failed:\n' .. vim.trim(res.stderr or ''), vim.log.levels.ERROR)
    end
    vim.ui.open(html)
  end))
end

return M
