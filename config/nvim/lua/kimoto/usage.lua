-- Counts each map this config defines, by its desc, so a weekly look can tell which ones get pressed
-- (bin/usage_tsv_report.sh nvim). Wraps vim.keymap.set before any map is set: a map from a file under
-- this config is counted, one from a plugin's own code is not. A press costs a table update, no write.
local U = require('kimoto.usage_tsv')
local counter = U.new({
  dir = (vim.env.XDG_STATE_HOME or (vim.env.HOME .. '/.local/state')) .. '/nvim-usage',
  mkdir = function(dir) vim.fn.mkdir(dir, 'p') end,
  id = vim.fn.getpid(),
})
local config_dir = vim.fn.resolve(vim.fn.stdpath('config'))
local set = vim.keymap.set

-- Whether the code calling vim.keymap.set lives in this config (resolved, as ~/.config is a link).
-- Memoized per file: resolving a path is most of what a map costs at startup.
local seen = {}
local function from_config()
  local source = debug.getinfo(3, 'S').source
  if seen[source] == nil then
    local path = source:sub(1, 1) == '@' and vim.fn.resolve(vim.fn.fnamemodify(source:sub(2), ':p')) or ''
    seen[source] = path:sub(1, #config_dir + 1) == config_dir .. '/'
  end
  return seen[source]
end

---@diagnostic disable-next-line: duplicate-set-field
vim.keymap.set = function(mode, lhs, rhs, opts)
  local name = opts and U.slug(opts.desc)
  if name and from_config() then
    if type(rhs) == 'function' then
      rhs = counter.wrap(name, rhs)
    elseif type(rhs) == 'string' and not opts.expr and counter.register(name) then
      -- An expr map that counts and returns the same keys: a count or a register typed before it, an
      -- operator waiting for its motion and a <Plug> all work as before (the e2e in
      -- test/e2e/nvim_guard_test.sh presses a count and a <Plug>). The count waits for the next tick, as
      -- an expr map may not write files. :map shows a Lua callback; the desc still says what it does.
      local keys = rhs:lower() == '<nop>' and '' or rhs
      opts = vim.tbl_extend('force', opts, { expr = true })
      rhs = function()
        vim.schedule(function() counter.hit(name) end)
        return keys
      end
    end
  end
  return set(mode, lhs, rhs, opts)
end

vim.api.nvim_create_autocmd({ 'FocusLost', 'VimLeavePre' }, { callback = function() counter.flush() end })
-- Also every 5 minutes, for an editor killed without VimLeavePre (a closed tmux pane).
vim.fn.timer_start(300000, function() counter.flush() end, { ['repeat'] = -1 })

return { hit = counter.hit, flush = counter.flush }
