# aaro-nvim

A Neovim config (see `editor-versions.env` for the target version and `README.md`
for what it does and why).

Instructions for agents live in `.agents/`. Follow them:

@.agents/code-comments.md

## Working in this repo

- Nothing in the config may install tools. Language tools come from the
  current project's virtualenv (`lua/aaron/project.lua`), and features whose
  tool is missing aren't registered.
- Run the tests with `tests/run.sh` (add `--with-tools` to also test the real
  beancount-lsp and debugpy). They need `nvim` (matching `editor-versions.env`)
  and `python3` on PATH and use throwaway XDG directories. CI
  (`.github/workflows/test.yml`) runs the same script on Linux and macOS.
- After changing plugins, commit the `nvim-pack-lock.json` that vim.pack
  writes; don't edit it by hand.
