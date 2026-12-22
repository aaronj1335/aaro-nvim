-- See README.md. Nothing here installs tools: a feature whose tool is missing
-- (from the project's virtualenv, or fzf/pandoc from PATH) is left out.

-- Pure Lua before the check so older Neovim versions still get the message
-- instead of crashing on newer vim.* APIs.
local init_dir = debug.getinfo(1, 'S').source:sub(2):match('^(.+[/\\])') or './'
local versions = io.open(init_dir .. 'editor-versions.env')
local min_nvim = versions and versions:read('*a'):match('NVIM_VERSION=(%d+%.%d+)')
if versions then
  versions:close()
end
if min_nvim and vim.fn.has('nvim-' .. min_nvim) == 0 then
  vim.api.nvim_echo({ { ('This config needs Neovim %s or newer.'):format(min_nvim), 'ErrorMsg' } }, true, {})
  return
end

-- VSCodeVim's leader. It replaces built-in g commands that share a second
-- key with a leader mapping (ge, gp, gh, gw, ...).
vim.g.mapleader = 'g'
vim.g.maplocalleader = ','

-- Options --------------------------------------------------------------------

vim.o.ignorecase = true
vim.o.smartcase = true
vim.o.expandtab = true
vim.o.shiftwidth = 2
vim.o.tabstop = 2
vim.o.softtabstop = 2
vim.o.scrolloff = 3
vim.o.undofile = true
vim.o.equalalways = false

-- Always reserve the sign column, so text doesn't shift sideways as
-- diagnostic signs come and go (e.g. entering and leaving insert mode).
vim.o.signcolumn = 'yes'

-- VS Code's renderWhitespace: trailing.
vim.o.list = true
vim.o.listchars = 'tab:▸ ,trail:·'

-- Mouse (iTerm2 reports it): keep the default mouse=nvi. A trackpad sends many
-- small wheel events, so one line per event reads as a glide.
vim.o.mousescroll = 'ver:1,hor:2'
vim.o.smoothscroll = true

-- Security: no modelines. Directory config runs from `.nvim/` only for
-- directories in trusted_directories.txt (lua/aaron/trust.lua), not via 'exrc'
-- (off by default).
vim.o.modeline = false

-- Completion: popup as you type from buffer words (and LSP, see LspAttach),
-- nothing inserted until you accept an item with <CR> or <Tab> (or <C-y>);
-- <Up>/<Down> move through the items.
vim.o.autocomplete = true
vim.o.complete = '.^5,w^5,b^5,u^5'
vim.o.completeopt = 'menuone,noselect,popup,fuzzy'

vim.g.netrw_banner = 0
vim.g.netrw_liststyle = 3
vim.g.netrw_winsize = -30 -- negative: columns, not percent

-- Keymaps --------------------------------------------------------------------

vim.keymap.set('n', 'U', '<C-r>', { desc = 'Redo' }) -- normal mode only, like VSCodeVim; visual U still uppercases
vim.keymap.set('n', '<Space>', '<Cmd>nohlsearch<Bar>echo<CR>', { desc = 'Clear search highlight' })
vim.keymap.set({ 'n', 'x' }, 'j', 'gj')
vim.keymap.set({ 'n', 'x' }, 'k', 'gk')
vim.keymap.set('n', '<leader>b', '<C-^>', { desc = 'Alternate buffer' })
-- Also on ,y, from the Vim config whose leader was comma.
vim.keymap.set('x', { '<leader>y', ',y' }, '"+y', { desc = 'Yank selection to clipboard' })
vim.keymap.set('n', { '<leader>y', ',y' }, '"+yy', { desc = 'Yank line to clipboard' })
vim.keymap.set('n', '<leader>e', '<Cmd>Lexplore<CR>', { desc = 'Toggle file tree' })
-- Open files are tabs in the tab bar (lua/aaron/editors.lua), so gt/gT walk
-- them instead of tab pages.
local editors = require('aaron.editors')
vim.keymap.set('n', 'gt', function()
  editors.cycle(vim.v.count1)
end, { desc = 'Next editor tab' })
vim.keymap.set('n', 'gT', function()
  editors.cycle(-vim.v.count1)
end, { desc = 'Previous editor tab' })
-- g< replaces the built-in "show the last command's output again".
vim.keymap.set('n', 'g<', function()
  editors.move(-vim.v.count1)
end, { desc = 'Move editor tab left' })
vim.keymap.set('n', 'g>', function()
  editors.move(vim.v.count1)
end, { desc = 'Move editor tab right' })
vim.keymap.set('n', '<leader>w', editors.close, { desc = 'Close editor tab' })
-- VS Code's hover: the full message, which virtual text cuts to one line.
vim.keymap.set('n', '<leader>h', vim.diagnostic.open_float, { desc = 'Show diagnostics under the cursor' })
-- Neovim's built-in LSP definition is <C-]>; gd is local-only. Buffer-local
-- <leader>d (:BeanDoctor) still takes precedence in beancount ledgers.
vim.keymap.set('n', 'gd', vim.lsp.buf.definition, { desc = 'Go to definition' })
-- <CR> and <Tab> accept, as in VS Code. 'autocomplete' forces 'completeopt'
-- noselect, so nothing is highlighted until <Down>; with nothing highlighted,
-- they take the top item, which VS Code would have preselected.
for _, key in ipairs({ '<CR>', '<Tab>' }) do
  vim.keymap.set('i', key, function()
    if vim.fn.pumvisible() == 0 then
      return key
    end
    return vim.fn.complete_info({ 'selected' }).selected == -1 and '<C-n><C-y>' or '<C-y>'
  end, { expr = true, desc = 'Accept completion item' })
end
-- macOS terminals send Esc-Delete for ⌥⌫, which Neovim reads as <M-BS>.
-- Unmapped, that falls back to <Esc> then <BS> and leaves insert mode.
vim.keymap.set({ 'i', 'c' }, '<M-BS>', '<C-w>', { desc = 'Delete word before the cursor' })

-- Cmd-P / Cmd-Shift-P / Cmd-Shift-O (VS Code's Go to Symbol). iTerm2 sends CSI-u sequences for these (see README),
-- which Neovim decodes as <D-…>. The leader versions work in any terminal.
local function quick_open()
  require('aaron.quickopen').open()
end
local function palette()
  require('aaron.palette').open()
end
local function go_to_symbol()
  require('aaron.quickopen').document_symbols()
end
vim.keymap.set('n', { '<D-p>', '<leader>p' }, quick_open, { desc = 'Quick open' })
vim.keymap.set('n', { '<D-S-p>', '<leader>P' }, palette, { desc = 'Command palette' })
vim.keymap.set('n', { '<D-S-o>', '<leader>o' }, go_to_symbol, { desc = 'Go to symbol in buffer' })

-- Cmd-/ toggles comments as in VS Code, through the built-in gc operator
-- (hence remap). gv keeps the selection so it can be toggled back.
vim.keymap.set('n', '<D-/>', 'gcc', { remap = true, desc = 'Toggle comment' })
vim.keymap.set('x', '<D-/>', 'gcgv', { remap = true, desc = 'Toggle comment' })
vim.keymap.set('i', '<D-/>', '<C-o>gcc', { remap = true, desc = 'Toggle comment' })

-- Plugins --------------------------------------------------------------------
-- Pinned by nvim-pack-lock.json (commit it). None of them builds native code.

vim.pack.add({
  'https://github.com/ibhagwan/fzf-lua',
  'https://github.com/EdenEast/nightfox.nvim',
  'https://github.com/tpope/vim-surround',
  'https://github.com/tpope/vim-repeat',
})
-- Installed and pinned like the others, but only loaded when a debug session
-- starts in a project that has debugpy (lua/aaron/dap.lua).
vim.pack.add({ 'https://github.com/mfussenegger/nvim-dap' }, { load = function() end })
require('aaron.pack_check').setup()

vim.cmd.colorscheme('nordfox')
require('aaron.quickopen').setup()
editors.setup()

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

vim.api.nvim_create_autocmd('LspAttach', {
  group = group,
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
      vim.lsp.inlay_hint.enable(true, { bufnr = ev.buf })
    end
  end,
})

-- Autocommands ---------------------------------------------------------------

vim.api.nvim_create_autocmd('BufReadPost', {
  group = group,
  desc = 'Restore the last cursor position',
  callback = function(ev)
    -- No 'filetype' yet: detection's BufReadPost is defined after this one.
    vim.api.nvim_create_autocmd('BufWinEnter', {
      group = group,
      buf = ev.buf,
      once = true,
      callback = function()
        if not vim.tbl_contains({ 'gitcommit', 'gitrebase', 'jj' }, vim.bo[ev.buf].filetype) then
          vim.cmd('silent! normal! g`"')
        end
      end,
    })
  end,
})

vim.api.nvim_create_autocmd('FileType', {
  group = group,
  pattern = 'gitcommit',
  desc = 'Spell-check commit messages',
  command = 'setlocal spell',
})

local autosaving = false

vim.api.nvim_create_autocmd('BufWritePre', {
  group = group,
  desc = 'Trim trailing whitespace (not in markdown or diffs)',
  callback = function(ev)
    local bo = vim.bo[ev.buf]
    if bo.filetype == 'markdown' or bo.filetype == 'diff' or bo.binary or not bo.modifiable then
      return
    end
    -- An autosave leaves the cursor's line alone, so a space you just typed
    -- before pressing <Esc> is still there when you continue.
    local pattern = (autosaving and [[\%(\%<.l\|\%>.l\)]] or '') .. [[\s\+$]]
    if vim.fn.search(pattern, 'nw') > 0 then
      local view = vim.fn.winsaveview()
      -- The trim joins your last change's undo step (undojoin) and leaves '.
      -- and g; on that change (keepjumps).
      vim.cmd('silent! undojoin | silent keepjumps keeppatterns %s/' .. pattern .. '//e')
      vim.fn.winrestview(view)
    end
  end,
})

vim.api.nvim_create_autocmd('BufWritePost', {
  group = group,
  desc = 'Make files that start with #!…/bin/ executable',
  callback = function(ev)
    local first = vim.api.nvim_buf_get_lines(ev.buf, 0, 1, false)[1] or ''
    if first:match('^#!.*/bin/') and not vim.uv.fs_access(ev.match, 'X') then
      vim.system({ 'chmod', '+x', ev.match })
    end
  end,
})

-- Autosave, like VS Code's files.autoSave: a second after you stop changing
-- text in normal mode or leave insert mode, and right away when Neovim loses
-- focus.
local autosave_timer = assert(vim.uv.new_timer())

local function autosave()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    -- Autocommands of an earlier write may have wiped it.
    if vim.api.nvim_buf_is_valid(buf) then
      local bo = vim.bo[buf]
      local name = vim.api.nvim_buf_get_name(buf)
      if
        name ~= ''
        -- Not 'acwrite' buffers such as vim.pack.update()'s review, whose
        -- :write does more than save.
        and bo.buftype == ''
        and bo.modified
        and bo.modifiable
        and not bo.readonly
        and vim.uv.fs_stat(vim.fs.dirname(name))
        -- Still typing: InsertLeave saves it.
        and not (buf == vim.api.nvim_get_current_buf() and vim.fn.mode():match('^[iR]'))
      then
        autosaving = true
        -- lockmarks: the write doesn't move '[ and '] (say, off the text you
        -- just pasted).
        vim.api.nvim_buf_call(buf, function()
          vim.cmd('silent! lockmarks update')
        end)
        autosaving = false
      end
    end
  end
end

vim.api.nvim_create_autocmd({ 'InsertLeave', 'TextChanged' }, {
  group = group,
  desc = 'Autosave after a second',
  callback = function()
    autosave_timer:start(1000, 0, vim.schedule_wrap(autosave))
  end,
})

vim.api.nvim_create_autocmd('FocusLost', { group = group, desc = 'Autosave', callback = autosave })

require('aaron.session').setup()

-- Last, so a trusted directory's `.nvim/` can override any of the above
-- before files from the command line are opened. A later :cd loads nothing.
require('aaron.trust').load(vim.fn.getcwd())
