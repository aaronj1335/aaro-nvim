-- Monthly check for plugin updates: at most once every 30 days, on startup
-- with a UI, ask each plugin's remote for its default branch's commit and, if
-- any differ from the installed ones, offer to open vim.pack.update() for
-- them. Nothing changes unless you say Yes and `:write` the review.
--
-- Startup waits for the check (at most TIMEOUT_MS) so a prompt can't eat keys
-- typed into the editor. Without network every remote fails fast and the next
-- start tries again; once any remote answers, the next check is a month away.
-- Plugins with a `version` are skipped: their target isn't the default branch.

local M = {}

M.interval = 30 * 24 * 60 * 60
local TIMEOUT_MS = 5000

function M.stamp_file()
  return vim.fs.joinpath(vim.fn.stdpath('state'), 'pack-update-check')
end

local function due(now, stamp)
  local ok, lines = pcall(vim.fn.readfile, stamp)
  local last = ok and tonumber(lines[1]) or nil
  -- A date in the future means the clock was wrong when it was written.
  return not last or now - last >= M.interval or now < last
end

-- Head commit per source, from `git ls-remote` run for all at once; failed
-- sources are missing.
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
    heads[src] = res.code == 0 and res.stdout:match('^(%x+)%s+HEAD') or nil
  end
  return heads
end

-- Returns the plugins with updates, or nil if nothing was checked. `opts`
-- overrides now, stamp, plugins, remote_heads, confirm and update (for tests).
function M.run(opts)
  opts = opts or {}
  local now = opts.now or os.time()
  local stamp = opts.stamp or M.stamp_file()
  if not due(now, stamp) then
    return nil
  end

  local by_src = {}
  for _, p in ipairs(opts.plugins or vim.pack.get(nil, { info = false })) do
    if p.spec.version == nil then
      by_src[p.spec.src] = p
    end
  end
  local srcs = vim.tbl_keys(by_src)
  table.sort(srcs)
  local heads = (opts.remote_heads or M.remote_heads)(srcs, TIMEOUT_MS)
  if next(heads) == nil then
    return nil
  end
  vim.fn.mkdir(vim.fs.dirname(stamp), 'p')
  vim.fn.writefile({ tostring(now) }, stamp)

  local names = {}
  for src, head in pairs(heads) do
    if by_src[src].rev ~= head then
      names[#names + 1] = by_src[src].spec.name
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
