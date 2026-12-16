# Code comments

Don't write comments that restate what the code does. A reader can see that
`vim.o.number = false` turns off line numbers, or that a loop walks the
buffer's lines; saying so again adds noise and goes stale when the code
changes.

Write a comment only when it tells the reader something the code can't:

- **Why**, when the reason isn't obvious: a VS Code setting being mirrored, a
  security choice, a workaround for a server or Neovim quirk.
- **Constraints and surprises**: ordering that matters, an API that rejects
  certain input, behavior that differs from what the name suggests.
- **Obscure Vim features**: what an unusual option or Ex modifier is for
  (`'shada'` flags, `:lockmarks`, `%N@func@` in 'tabline'), since few readers
  know them by heart.

Functions get no doc comments or LuaLS annotations (`---@param`,
`---@return`, `---@class`): their names and code say what they take and
return. Comment a function only for a contract the code doesn't show, such as
what a returned value means. A module gets a header only when its name
doesn't say what it's for, or to give the reasoning behind its design.

Examples:

```lua
-- Bad: restates the code.
-- Set the leader to comma.
vim.g.mapleader = ','

-- Bad: narrates the loop.
-- Loop over the lines and trim each one.
for i, line in ipairs(lines) do

-- Bad: a docstring that repeats the signature.
--- @param buf integer
--- @return boolean
local function is_file(buf)

-- Good: the reason isn't in the code.
-- An autosave leaves the cursor's line alone, so a space you just typed
-- before pressing <Esc> is still there when you continue.
local pattern = (autosaving and [[\%(\%<.l\|\%>.l\)]] or '') .. [[\s\+$]]

-- Good: a constraint the reader would otherwise trip over.
-- The server rejects a missing or non-object initializationOptions.
params.initializationOptions = main and { root_file = main } or vim.empty_dict()
```

When you change code, update or delete any comment it makes wrong. When you
touch code with a comment that only restates it, delete the comment.
