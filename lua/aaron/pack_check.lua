--- Monthly check for plugin updates.
---
--- At most once every 30 days, on startup with a UI, ask each plugin's remote
--- for the commit its default branch points to and compare it with the
--- installed one. If any differ, offer to open vim.pack.update() for them;
--- answering No just continues to the editor. Nothing is downloaded or changed
--- unless you say Yes and then `:write` the review buffer (and the lockfile
--- change is yours to commit).
---
--- Startup waits for the check, at most `timeout_ms`, so a prompt can't eat
--- keys typed into the editor. Without network every remote fails quickly and
--- the check is retried at the next start; once any remote answers, the date
--- is recorded and the next check is a month away, whatever you answer.
---
--- Plugins with a `version` in their spec are skipped: their target isn't the
--- default branch.

local M = {}

M.interval = 30 * 24 * 60 * 60
M.timeout_ms = 5000

--- @return string
function M.stamp_file()
  return vim.fs.joinpath(vim.fn.stdpath('state'), 'pack-update-check')
end

--- @param now integer
--- @param stamp string
--- @return boolean
local function due(now, stamp)
  local ok, lines = pcall(vim.fn.readfile, stamp)
  local last = ok and tonumber(lines[1]) or nil
  -- A date in the future means the clock was wrong when it was written.
  return not last or now - last >= M.interval or now < last
end

--- Starts `git ls-remote` for every source at once.
--- @param srcs string[]
--- @param timeout_ms integer
--- @return table<string, string> head commit per source; failed sources are missing
function M.remote_heads(srcs, timeout_ms)
  local jobs = {}
  for _, src in ipairs(srcs) do
    -- No credential prompts: a public plugin that asks for a password has
    -- moved or gone, and a prompt would hang startup.
    local ok, job = pcall(vim.system, { 'git', 'ls-remote', '--', src, 'HEAD' }, {
      text = true,
      timeout = timeout_ms,
      env = { GIT_TERMINAL_PROMPT = '0', GIT_ASKPASS = '', SSH_ASKPASS = '' },
    })
    if ok then
      jobs[src] = job
    end
  end
  local heads = {}
  for src, job in pairs(jobs) do
    local res = job:wait()
    local sha = res.code == 0 and res.stdout:match('^(%x+)%s+HEAD') or nil
    if sha then
      heads[src] = sha
    end
  end
  return heads
end

--- @class aaron.pack_check.Opts
--- @field now? integer
--- @field stamp? string
--- @field plugins? table[] entries as from vim.pack.get()
--- @field remote_heads? fun(srcs: string[], timeout_ms: integer): table<string, string>
--- @field confirm? fun(names: string[]): boolean
--- @field update? fun(names: string[])

--- Runs the check if it's due. Does nothing when it isn't.
--- @param opts? aaron.pack_check.Opts
--- @return string[]? names plugins with updates, nil if nothing was checked
function M.run(opts)
  opts = opts or {}
  local now = opts.now or os.time()
  local stamp = opts.stamp or M.stamp_file()
  if not due(now, stamp) then
    return nil
  end

  local plugins = opts.plugins or vim.pack.get(nil, { info = false })
  local by_src, srcs = {}, {}
  for _, p in ipairs(plugins) do
    if p.spec.version == nil then
      by_src[p.spec.src] = by_src[p.spec.src] or {}
      table.insert(by_src[p.spec.src], p)
      table.insert(srcs, p.spec.src)
    end
  end
  if #srcs == 0 then
    return nil
  end

  local heads = (opts.remote_heads or M.remote_heads)(srcs, M.timeout_ms)
  if next(heads) == nil then
    return nil
  end
  vim.fn.mkdir(vim.fs.dirname(stamp), 'p')
  vim.fn.writefile({ tostring(now) }, stamp)

  local names = {}
  for src, head in pairs(heads) do
    for _, p in ipairs(by_src[src]) do
      if p.rev ~= head then
        table.insert(names, p.spec.name)
      end
    end
  end
  table.sort(names)

  if #names > 0 then
    local confirm = opts.confirm
      or function(n)
        local msg = 'Plugin updates available: ' .. table.concat(n, ', ') .. '\nReview them now?'
        return vim.fn.confirm(msg, '&Yes\n&No', 1) == 1
      end
    if confirm(names) then
      (opts.update or vim.pack.update)(names)
    end
  end
  return names
end

--- Checks once Neovim has started, if it has a UI and the check is due.
function M.setup()
  vim.api.nvim_create_autocmd('VimEnter', {
    once = true,
    callback = function()
      if #vim.api.nvim_list_uis() == 0 or not due(os.time(), M.stamp_file()) then
        return
      end
      vim.api.nvim_echo({ { 'Checking for plugin updates…' } }, false, {})
      vim.cmd.redraw()
      M.run()
      vim.api.nvim_echo({ { '' } }, false, {})
    end,
  })
end

return M
