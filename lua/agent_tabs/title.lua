local config = require('agent_tabs.config')
local sessions = require('agent_tabs.sessions')

local M = {}

local function clean(value)
  local text = tostring(value or ''):gsub('[%c\127]', ' '):gsub('%%', '%%%%'):gsub('%s+', ' ')
  return vim.fn.strcharpart(vim.trim(text), 0, 48)
end

local function icon(workspace)
  local unread = false
  for _, tab in ipairs(workspace.tabs) do
    if tab.status == 'running' or tab.status == 'starting' then
      return '●'
    end
    unread = unread or tab.unread_done
  end
  return unread and '○' or ''
end

function M.title()
  local workspace = sessions.workspace()
  local project = clean(vim.fn.fnamemodify(workspace.root, ':t'))
  local status = icon(workspace)
  return status ~= '' and ('%s %s'):format(project, status) or project
end

function M.refresh()
  if vim.o.title then
    vim.o.titlestring = vim.o.titlestring
    vim.cmd.redraw()
  end
end

function M.setup()
  local opts = config.values.terminal_title
  if not opts.enabled then
    return
  end

  if vim.o.titleold == '' then
    vim.o.titleold = vim.fn.fnamemodify(vim.fn.getcwd(), ':~')
  end
  vim.o.titlestring = "%{%v:lua.require'agent_tabs.title'.title()%}"
  vim.o.title = true

  sessions.subscribe(M.refresh)
  local group = vim.api.nvim_create_augroup('AgentTabsTitle', { clear = true })
  vim.api.nvim_create_autocmd('DirChanged', {
    group = group,
    callback = M.refresh,
  })
end

return M
