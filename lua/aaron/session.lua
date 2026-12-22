-- Starting `nvim` with no files (and no stdin) in a directory with `.git`,
-- `.hg` or `.venv` restores that directory's last session and saves it again
-- on exit. Starting with files, anywhere else, or to run a script neither
-- restores nor saves. Sessions are scripts this config writes, kept in
-- stdpath('state'); nothing from the project is sourced.

local M = {}

function M.file(root)
  return vim.fs.joinpath(vim.fn.stdpath('state'), 'sessions', vim.fs.slug(root) .. '.vim')
end

-- :mksession saves netrw's tree as `edit NetrwTreeListing`, which restores as
-- an empty file that :Lexplore doesn't toggle. At exit, close the :Lexplore
-- sidebars and have the session reopen them.
local function close_trees()
  local trees, cur = {}, vim.api.nvim_get_current_win()
  for nr, tab in ipairs(vim.api.nvim_list_tabpages()) do
    local wins = vim.api.nvim_tabpage_list_wins(tab)
    for _, win in ipairs(wins) do
      local buf = vim.api.nvim_win_get_buf(win)
      if buf == vim.t[tab].netrw_lexbufnr then
        -- Tab pages share one tree buffer; the window has the tree's root.
        local width = #wins > 1 and vim.api.nvim_win_get_width(win) or nil
        table.insert(trees, { tab = nr, dir = vim.w[win].netrw_treetop, width = width, focus = win == cur })
        if width then
          vim.api.nvim_win_close(win, true)
        else
          -- Closing a tab page's last window would renumber the tab pages.
          vim.api.nvim_win_call(win, vim.cmd.enew)
        end
      elseif vim.bo[buf].filetype == 'netrw' then
        -- A tree opened in place of a file (:Explore) goes back to the file.
        vim.api.nvim_win_call(win, function()
          vim.cmd('silent! buffer #')
        end)
      end
    end
  end
  return trees
end

function M.reopen_trees(trees)
  local focus = vim.api.nvim_get_current_win()
  for _, tree in ipairs(trees) do
    local tab = vim.api.nvim_list_tabpages()[tree.tab]
    if tab then
      vim.api.nvim_set_current_tabpage(tab)
      local dir = tree.dir and vim.fn.isdirectory(tree.dir) == 1 and vim.fn.fnameescape(tree.dir) or nil
      vim.cmd.Lexplore(dir)
      if tree.width then
        vim.api.nvim_win_resize(0, tree.width, -1)
      else
        vim.cmd.only()
      end
      focus = tree.focus and vim.api.nvim_get_current_win() or focus
    end
  end
  vim.api.nvim_set_current_win(focus)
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
  local stdin = false
  vim.api.nvim_create_autocmd('StdinReadPre', {
    once = true,
    callback = function()
      stdin = true
    end,
  })
  vim.api.nvim_create_autocmd('VimEnter', {
    once = true,
    -- So the restored buffers get their BufRead/FileType autocommands
    -- (filetype, LSP, cursor position).
    nested = true,
    callback = function()
      if stdin then
        return
      end
      -- Before restoring, so a session that fails to load is replaced at exit.
      vim.api.nvim_create_autocmd('VimLeavePre', {
        callback = function()
          local trees = close_trees()
          vim.fs.mkdir(vim.fs.dirname(file), { parents = true })
          vim.cmd.mksession({ vim.fn.fnameescape(file), bang = true })
          local function call(fn, arg)
            return ('lua %s(%s)'):format(fn, vim.inspect(arg, { newline = ' ', indent = '' }))
          end
          -- :mksession lists buffers by number, which loses moved tabs' order.
          local names = vim.tbl_map(vim.api.nvim_buf_get_name, require('aaron.editors').list())
          local lines = { call("require('aaron.editors').restore_order", names) }
          if #trees > 0 then
            lines[#lines + 1] = call("require('aaron.session').reopen_trees", trees)
          end
          vim.fn.writefile(lines, file, 'a')
        end,
      })
      if vim.uv.fs_stat(file) then
        vim.cmd.source(vim.fn.fnameescape(file))
      end
    end,
  })
end

return M
