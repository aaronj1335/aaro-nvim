# aaro-nvim

My Neovim setup for beancount ledgers, markdown and Python, running in iTerm2.
Nothing in it installs tools: a feature whose tool is missing isn't registered.

## Install

```bash
brew install neovim fzf     # Neovim version in editor-versions.env; fzf for Quick Open and pickers
brew install pandoc         # optional: :MarkdownPreview
git clone git@github.com:aaronj1335/aaro-nvim.git ~/.config/nvim
nvim
```

Answer Yes when the first start asks to install the plugins pinned in
`nvim-pack-lock.json`. If you keep the clone elsewhere, symlink it to
`~/.config/nvim`.

## Trust a directory

Project tools (language servers, debugger, beancount) and a directory's
`.nvim/*.lua` only run for directories listed, one absolute path per line, in
`~/.config/trusted_directories.txt`. Nothing writes this file for you:

```
/Users/aaronstacy/finances
/Users/aaronstacy/code/some-project
```

Paths must match exactly; listing a parent doesn't trust its children.
`.nvim/` runs only when `nvim` is started in that directory.

## Set up a project

Tools come from the project's `.venv/` (or `venv/`), so install them there.

A beancount ledger:

```bash
cd ~/finances
uv init --bare
uv add beancount
uv add --dev beancount-lsp
```

For a multi-file ledger, name the main file in the ledger's `.nvim/init.lua`
and start `nvim` from that directory:

```lua
vim.g.beancount_main = 'main.beancount'
```

A Python project:

```bash
uv add --dev pyright ruff debugpy
```

`:DebugTest` ("Debug: test at cursor") runs `pytest` by default. For `unittest`
or a custom test runner, set `test_runner` in the project's `.nvim/init.lua`:

```lua
-- 'pytest' (default), 'unittest', or a function(ctx) returning a dap config
require('aaron.dap').test_runner = function(ctx)
  return {
    program = ctx.env.root .. '/scripts/test.py',
    args = { ctx.relpath, '-k', ctx.func },
  }
end
```

Reopen a file (`:e`) after installing a tool while Neovim is running.

## Reopening a project

Start `nvim` with no files in a directory that has `.git`, `.hg` or `.venv`
and it reopens the tabs and windows you had open there when you last quit,
including the file tree (`<leader>e`).
`nvim somefile` opens just that file and leaves the saved session alone.
Sessions are kept in `~/.local/state/nvim/sessions/`; delete one to start
fresh.

## iTerm2, zsh and git

Under Profiles → Keys → Key Mappings, add these with the action "Send Escape
Sequence" so ⌘P, ⌘⇧P, ⌘⇧O (go to symbol) and ⌘/ (toggle comment) reach Neovim:

| Shortcut | Escape sequence |
|---|---|
| ⌘P | `[112;9u` |
| ⌘⇧P | `[112;10u` |
| ⌘⇧O | `[111;10u` |
| ⌘/ | `[47;9u` |

If ⌘P still opens Print, reassign that menu item under System Settings →
Keyboard → Keyboard Shortcuts → App Shortcuts.

In `~/.zshrc`:

```zsh
export EDITOR=nvim
export MANPAGER='nvim +Man!'
alias vim=nvim

# The ⌘P/⌘⇧P/⌘⇧O/⌘/ mappings apply at the shell prompt too; ignore them there.
_noop() {}
zle -N _noop
bindkey '^[[112;9u' _noop
bindkey '^[[112;10u' _noop
bindkey '^[[111;10u' _noop
bindkey '^[[47;9u' _noop
```

```bash
git config --global core.editor nvim
```

## Tabs and the sidebar

Like VS Code, open files are tabs in a bar across the top, and ⌘P switches
the editor to the file you pick. Opening a file never moves the file tree
(`ge`) or the outline (`gO`), because the tabs are buffers shown in one
window, not Neovim tab pages. A beancount outline follows you to the next
ledger.

| Key | Action |
|---|---|
| `gt` / `gT` | Next / previous tab |
| `g>` / `g<` | Move the tab right / left (the order is kept in the session) |
| `gw` | Close the tab (refused if it has unsaved changes) |
| `:q` | Close the tab; with one tab left, quit, even from the file tree (`:q!` discards changes) |
| click / middle-click | Show / close a tab |

## Staying up to date

- Plugins: `:packupdate` (or "Update plugins" in the command
  palette), review, `:write`, then commit `nvim-pack-lock.json`. Once a month
  startup checks the plugins' repositories and, if any has new commits, asks
  whether to open that review; No (or no network) just starts the editor.
- Neovim, fzf and pandoc are pinned in `editor-versions.env`, which the
  [Renovate](https://github.com/apps/renovate) app updates once installed on
  this repository. `bin/editor-update` upgrades the installed ones to match.

## Tests

```bash
tests/run.sh
```

Add `--with-tools` to also test the real beancount-lsp and debugpy (needs `uv`).
