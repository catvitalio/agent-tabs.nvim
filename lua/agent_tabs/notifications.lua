local config = require('agent_tabs.config')

local M = {}

local function clean(value)
  local text = tostring(value or ''):gsub('[%c\127]', ' '):gsub('%s+', ' ')
  return vim.fn.strcharpart(vim.trim(text), 0, 240)
end

function M.send(message)
  local text = clean(message)
  if text == '' then
    return false
  end

  local ok, err = pcall(vim.api.nvim_chan_send, vim.v.stderr, '\27]9;' .. text .. '\27\\')
  if not ok then
    return false, err
  end
  return true
end

function M.event(workspace, tab, event)
  local opts = config.values.notifications
  if not opts.enabled then
    return
  end

  local result
  if event == 'Stop' and opts.on_stop then
    result = 'finished'
  elseif event == 'StopFailure' and opts.on_error then
    result = 'failed'
  else
    return
  end

  local ui = require('agent_tabs.ui')
  local active = workspace.tabs[workspace.active] == tab
  if opts.only_unfocused and active and ui.is_visible() and ui.root == workspace.root then
    return
  end

  local title = vim.fn.strcharpart(clean(tab.title), 0, 160)
  return M.send(('%s %s: %s'):format(tab.agent, result, title))
end

return M
