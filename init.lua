-- Neovim config (Neovim >= 0.12). See README.md.
--
-- Nothing here installs tools. Features that need one are enabled only when
-- it's present: language tools (beancount, debugpy, Python language servers)
-- must be installed in the current project's virtualenv
-- (lua/aaron/project.lua); `fzf` and `pandoc` are used when they're on PATH.

if vim.fn.has('nvim-0.12') == 0 then
  vim.api.nvim_echo({ { 'This config needs Neovim 0.12 or newer.', 'ErrorMsg' } }, true, {})
  return
end

-- VSCodeVim's leader. It replaces built-in g commands that share a second
-- key with a leader mapping (gc, gd, ge, gp, gh, ...).
vim.g.mapleader = 'g'
vim.g.maplocalleader = ','

-- Options --------------------------------------------------------------------

local o = vim.o

o.ignorecase = true
o.smartcase = true
o.expandtab = true
o.shiftwidth = 2
o.tabstop = 2
o.softtabstop = 2
o.scrolloff = 3
o.undofile = true
o.equalalways = false

-- Always reserve the sign column, so text doesn't shift sideways as
-- diagnostic signs come and go (e.g. entering and leaving insert mode).
o.signcolumn = 'yes'

-- VS Code's renderWhitespace: trailing.
o.number = false
o.list = true
o.listchars = 'tab:▸ ,trail:·'

-- Mouse (iTerm2 reports it): keep the default mouse=nvi. A trackpad sends many
-- small wheel events, so one line per event reads as a glide.
o.mousescroll = 'ver:1,hor:2'
o.smoothscroll = true

-- Security: no modelines. Directory config runs from `.nvim/` only for
-- directories in trusted_directories.txt (lua/aaron/trust.lua), not via 'exrc'.
o.modeline = false
o.exrc = false

-- Completion: popup as you type from buffer words (and LSP, see LspAttach),
-- nothing inserted until you pick an item (<Tab>/<S-Tab>, <C-y> to accept).
o.autocomplete = true
o.complete = '.^5,w^5,b^5,u^5'
o.completeopt = 'menuone,noselect,popup,fuzzy'

vim.g.netrw_banner = 0
vim.g.netrw_liststyle = 3
vim.g.netrw_winsize = -30 -- negative: columns, not percent

-- Keymaps --------------------------------------------------------------------

local map = vim.keymap.set

map('n', 'U', '<C-r>', { desc = 'Redo' }) -- normal mode only, like VSCodeVim; visual U still uppercases
map('n', '<Space>', '<Cmd>nohlsearch<Bar>echo<CR>', { desc = 'Clear search highlight' })
map({ 'n', 'x' }, 'j', 'gj')
map({ 'n', 'x' }, 'k', 'gk')
map('n', '<leader>b', '<C-^>', { desc = 'Alternate buffer' })
map('x', '<leader>y', '"+y', { desc = 'Yank selection to clipboard' })
map('n', '<leader>y', '"+yy', { desc = 'Yank line to clipboard' })
-- Also on ,y, from the Vim config whose leader was comma.
map('x', ',y', '"+y', { desc = 'Yank selection to clipboard' })
map('n', ',y', '"+yy', { desc = 'Yank line to clipboard' })
map('n', '<leader>e', '<Cmd>Lexplore<CR>', { desc = 'Toggle file tree' })
-- Open files are tabs in the tab bar (lua/aaron/editors.lua), so gt/gT walk
-- them instead of tab pages.
map('n', 'gt', function()
  require('aaron.editors').cycle(vim.v.count1)
end, { desc = 'Next editor tab' })
map('n', 'gT', function()
  require('aaron.editors').cycle(-vim.v.count1)
end, { desc = 'Previous editor tab' })
map('n', '<leader>w', function()
  require('aaron.editors').close()
end, { desc = 'Close editor tab' })
-- VS Code's hover: the full message, which virtual text cuts to one line.
map('n', '<leader>h', vim.diagnostic.open_float, { desc = 'Show diagnostics under the cursor' })
map('i', '<Tab>', function()
  return vim.fn.pumvisible() == 1 and '<C-n>' or '<Tab>'
end, { expr = true, desc = 'Next completion item' })
map('i', '<S-Tab>', function()
  return vim.fn.pumvisible() == 1 and '<C-p>' or '<S-Tab>'
end, { expr = true, desc = 'Previous completion item' })
-- macOS terminals send Esc-Delete for ⌥⌫, which Neovim reads as <M-BS>.
-- Unmapped, that falls back to <Esc> then <BS> and leaves insert mode.
map({ 'i', 'c' }, '<M-BS>', '<C-w>', { desc = 'Delete word before the cursor' })

-- Cmd-P / Cmd-Shift-P. iTerm2 sends CSI-u sequences for these (see README),
-- which Neovim decodes as <D-…>. The leader versions work in any terminal.
local function quick_open()
  require('aaron.quickopen').open()
end
local function palette()
  require('aaron.palette').open()
end
map('n', '<D-p>', quick_open, { desc = 'Quick open' })
map('n', '<leader>p', quick_open, { desc = 'Quick open' })
map('n', '<D-S-p>', palette, { desc = 'Command palette' })
map('n', '<D-P>', palette, { desc = 'Command palette' })
map('n', '<leader>P', palette, { desc = 'Command palette' })

-- Plugins --------------------------------------------------------------------
-- Pinned by nvim-pack-lock.json (commit it). None of them builds native code.

local gh = function(repo)
  return 'https://github.com/' .. repo
end

vim.pack.add({
  gh('ibhagwan/fzf-lua'),
  gh('EdenEast/nightfox.nvim'),
  gh('tpope/vim-surround'),
  gh('tpope/vim-repeat'),
})
-- Installed and pinned like the others, but only loaded when a debug session
-- starts in a project that has debugpy (lua/aaron/dap.lua).
vim.pack.add({ gh('mfussenegger/nvim-dap') }, { load = function() end })
require('aaron.pack_check').setup()

pcall(vim.cmd.colorscheme, 'nordfox')
require('aaron.quickopen').setup()
require('aaron.editors').setup()

-- LSP and diagnostics ----------------------------------------------------------

vim.diagnostic.config({ virtual_text = true, severity_sort = true })

-- Each config in lsp/ decides per buffer whether to start.
vim.lsp.enable({
  'beancount',
  'beancount_outline',
  'pyright',
  'ruff',
})

local group = vim.api.nvim_create_augroup('aaron', { clear = true })
local autocmd = function(event, opts)
  opts.group = group
  vim.api.nvim_create_autocmd(event, opts)
end

autocmd('LspAttach', {
  desc = 'LSP completion and inlay hints',
  callback = function(ev)
    local client = vim.lsp.get_client_by_id(ev.data.client_id)
    if not client then
      return
    end
    if client:supports_method('textDocument/completion', ev.buf) then
      vim.lsp.completion.enable(true, client.id, ev.buf, { autotrigger = true })
      -- LSP items first in the as-you-type popup ('omnifunc' is the LSP's).
      if not vim.bo[ev.buf].complete:find('^o') then
        vim.bo[ev.buf].complete = 'o^10,' .. vim.bo[ev.buf].complete
      end
    end
    if client:supports_method('textDocument/inlayHint', ev.buf) then
      -- e.g. the implied balancing amount of a beancount transaction
      vim.lsp.inlay_hint.enable(true, { bufnr = ev.buf })
    end
  end,
})

-- Autocommands ---------------------------------------------------------------

autocmd('BufReadPost', {
  desc = 'Restore the last cursor position',
  callback = function(ev)
    autocmd('BufWinEnter', {
      buffer = ev.buf,
      once = true,
      callback = function()
        local ft = vim.bo[ev.buf].filetype
        if ft == 'gitcommit' or ft == 'gitrebase' or ft == 'jj' then
          return
        end
        local mark = vim.api.nvim_buf_get_mark(ev.buf, '"')
        if mark[1] > 1 and mark[1] <= vim.api.nvim_buf_line_count(ev.buf) then
          pcall(vim.api.nvim_win_set_cursor, 0, mark)
        end
      end,
    })
  end,
})

autocmd('FileType', {
  pattern = 'gitcommit',
  desc = 'Spell-check commit messages',
  callback = function()
    vim.opt_local.spell = true
  end,
})

autocmd('BufWritePre', {
  desc = 'Trim trailing whitespace (not in markdown or diffs)',
  callback = function(ev)
    local buf = ev.buf
    local bo = vim.bo[buf]
    if bo.filetype == 'markdown' or bo.filetype == 'diff' or bo.binary or not bo.modifiable then
      return
    end
    if vim.b[buf].keep_whitespace then
      return
    end
    -- An autosave leaves the cursor's line alone, so a space you just typed
    -- before pressing <Esc> is still there when you continue.
    local skip = vim.b[buf].autosaving and vim.api.nvim_win_get_cursor(0)[1] or nil
    local joined = false
    for i, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
      local trimmed = line:gsub('[ \t]+$', '')
      if trimmed ~= line and i ~= skip then
        if not joined then
          joined = pcall(vim.cmd.undojoin) or true
        end
        vim.api.nvim_buf_set_lines(buf, i - 1, i, false, { trimmed })
      end
    end
  end,
})

autocmd('BufWritePost', {
  desc = 'Make files that start with #!…/bin/ executable',
  callback = function(ev)
    local first = vim.api.nvim_buf_get_lines(ev.buf, 0, 1, false)[1] or ''
    if first:match('^#!') and first:find('/bin/', 1, true) and not vim.uv.fs_access(ev.match, 'X') then
      vim.system({ 'chmod', '+x', ev.match })
    end
  end,
})

-- Autosave, like VS Code's files.autoSave: a second after you stop changing
-- text in normal mode or leave insert mode, and right away when Neovim loses
-- focus. Only real, named, modifiable files.
local autosave_timer = assert(vim.uv.new_timer())

local function autosave(buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local bo = vim.bo[buf]
  local name = vim.api.nvim_buf_get_name(buf)
  if bo.buftype ~= '' or not bo.modified or not bo.modifiable or bo.readonly or name == '' then
    return
  end
  if not vim.uv.fs_stat(vim.fs.dirname(name)) then
    return
  end
  if buf == vim.api.nvim_get_current_buf() and vim.fn.mode():match('^[iR]') then
    return -- typing; InsertLeave saves it
  end
  vim.b[buf].autosaving = true
  vim.api.nvim_buf_call(buf, function()
    vim.cmd('silent! lockmarks update')
  end)
  vim.b[buf].autosaving = nil
end

local function autosave_all()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    autosave(buf)
  end
end

autocmd({ 'InsertLeave', 'TextChanged' }, {
  desc = 'Autosave after a second',
  callback = function()
    autosave_timer:stop()
    autosave_timer:start(1000, 0, vim.schedule_wrap(autosave_all))
  end,
})

autocmd('FocusLost', { desc = 'Autosave', callback = autosave_all })

require('aaron.session').setup()

-- Last, so a trusted directory's `.nvim/` can override any of the above
-- before files from the command line are opened.
require('aaron.trust').setup()
