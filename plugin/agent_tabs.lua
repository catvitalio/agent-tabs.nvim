if vim.g.loaded_agent_tabs then
  return
end
vim.g.loaded_agent_tabs = true

vim.api.nvim_create_user_command('AgentTabsToggle', function()
  require('agent_tabs').toggle()
end, {})

vim.api.nvim_create_user_command('AgentTabsNew', function()
  require('agent_tabs').new_session()
end, {})

vim.api.nvim_create_user_command('AgentTabsFork', function()
  require('agent_tabs').fork()
end, {})

vim.api.nvim_create_user_command('AgentTabsClose', function()
  require('agent_tabs').close()
end, {})

vim.api.nvim_create_user_command('AgentTabsReopen', function()
  require('agent_tabs').reopen()
end, {})

vim.api.nvim_create_user_command('AgentTabsNext', function()
  require('agent_tabs').next()
end, {})

vim.api.nvim_create_user_command('AgentTabsPrevious', function()
  require('agent_tabs').previous()
end, {})
