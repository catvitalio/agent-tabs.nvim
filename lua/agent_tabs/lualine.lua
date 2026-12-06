local config = require('agent_tabs.config')
local sessions = require('agent_tabs.sessions')

local M = {
  frame = 1,
  timer = nil,
}

local function running(workspace)
  for _, tab in ipairs(workspace.tabs) do
    if tab.status == 'running' or tab.status == 'starting' then
      return true
    end
  end
  return false
end

local function waiting(workspace)
  for _, tab in ipairs(workspace.tabs) do
    if tab.waiting_for_input then
      return true
    end
  end
  return false
end

local function redraw()
  if package.loaded.lualine then
    require('lualine').refresh({ place = { 'statusline' } })
  else
    vim.cmd.redrawstatus()
  end
end

local function stop_timer()
  if M.timer then
    M.timer:stop()
    M.timer:close()
    M.timer = nil
  end
end

local function sync_timer(workspace)
  if waiting(workspace) or not running(workspace) then
    stop_timer()
    return
  end
  if M.timer then
    return
  end

  M.timer = vim.uv.new_timer()
  M.timer:start(config.values.spinner.interval, config.values.spinner.interval, function()
    vim.schedule(function()
      if not running(sessions.workspace()) then
        stop_timer()
      else
        M.frame = M.frame + 1
      end
      redraw()
    end)
  end)
end

function M.color()
  local workspace = sessions.workspace()
  if waiting(workspace) then
    return 'WarningMsg'
  end
  return running(workspace) and 'AgentTabsSpinner' or 'BufferCurrentMod'
end

function M.component()
  local workspace = sessions.workspace()
  sync_timer(workspace)
  if waiting(workspace) then
    return '?'
  end
  if running(workspace) then
    local frames = config.values.spinner.frames
    return frames[((M.frame - 1) % #frames) + 1]
  end
  for _, tab in ipairs(workspace.tabs) do
    if tab.unread_done then
      return '●'
    end
  end
  return ''
end

function M.refresh()
  sync_timer(sessions.workspace())
  redraw()
end

function M.setup()
  sessions.subscribe(M.refresh)
  local group = vim.api.nvim_create_augroup('AgentTabsLualine', { clear = true })
  vim.api.nvim_create_autocmd('VimLeavePre', {
    group = group,
    callback = stop_timer,
  })
end

return M
