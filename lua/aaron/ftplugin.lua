-- Buffer-local settings for ftplugins, each recorded in b:undo_ftplugin as it's
-- made, so the undo can't drift from what was set.

local M = {}

function M.undo(buf, cmd)
  local prev = vim.b[buf].undo_ftplugin
  vim.b[buf].undo_ftplugin = (prev and prev ~= '') and (prev .. ' | ' .. cmd) or cmd
end

function M.map(buf, mode, lhs, rhs, desc)
  vim.keymap.set(mode, lhs, rhs, { buffer = buf, desc = desc })
  -- Through :execute, because :unmap reads a `|` as part of the key, which
  -- would swallow the rest of the undo chain.
  M.undo(buf, ("silent! exe '%sunmap <buffer> %s'"):format(mode, (lhs:gsub("'", "''"))))
end

function M.command(buf, name, fn, opts)
  vim.api.nvim_buf_create_user_command(buf, name, fn, opts)
  M.undo(buf, 'silent! delcommand -buffer ' .. name)
end

return M
