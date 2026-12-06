local M = {}
local configured = false

local function restore_sessions()
  if #vim.api.nvim_list_uis() == 0 then
    return
  end

  local _, errors = require('agent_tabs.sessions').restore()
  if #errors > 0 then
    vim.notify(
      'agent-tabs: failed to restore sessions\n' .. table.concat(errors, '\n'),
      vim.log.levels.WARN
    )
  end
end

local function ensure_setup()
  if not configured then
    M.setup()
  end
end

function M.setup(opts)
  local config = require('agent_tabs.config')
  local sessions = require('agent_tabs.sessions')
  local ui = require('agent_tabs.ui')

  config.setup(opts)
  if configured then
    return
  end
  configured = true

  ui.setup()
  require('agent_tabs.terminal').setup()
  require('agent_tabs.lualine').setup()
  require('agent_tabs.title').setup()
  require('agent_tabs.notifications').setup()
  sessions.subscribe(function(workspace)
    ui.render(workspace)
  end)

  local keys = config.values.keymaps
  if keys.toggle then
    vim.keymap.set({ 'n', 't' }, keys.toggle, M.toggle, { desc = 'Toggle agents' })
  end
  if config.values.auto_restore and #vim.api.nvim_list_uis() > 0 then
    vim.schedule(restore_sessions)
  end
end

function M.open(path)
  ensure_setup()
  local sessions = require('agent_tabs.sessions')
  local workspace, tab = sessions.current(path)
  if not tab then
    return M.new_session({ cwd = workspace.root })
  end
  sessions.mark_read(tab.id)
  require('agent_tabs.ui').show(workspace.root)
end

function M.toggle()
  ensure_setup()
  local ui = require('agent_tabs.ui')
  if ui.is_visible() then
    ui.hide()
  else
    M.open()
  end
end

function M.pick_agent(opts)
  ensure_setup()
  local choices = require('agent_tabs.config').values.agent_picker
  local cwd = require('agent_tabs.project').root(opts and opts.cwd)
  local function open_agent(agent)
    if agent then
      local ok, err = pcall(M.new_session, { cwd = cwd, agent = agent })
      if not ok then
        vim.notify(tostring(err), vim.log.levels.ERROR)
      end
    end
  end

  if #choices == 1 then
    open_agent(choices[1])
    return
  end

  vim.ui.select(choices, {
    prompt = 'Open agent',
    snacks = { sort = { fields = { 'idx' } } },
  }, open_agent)
end

function M.new_session(opts)
  ensure_setup()
  opts = opts or {}
  local tab = require('agent_tabs.sessions').create(opts)
  require('agent_tabs.ui').show(opts.cwd)
  return tab
end

function M.open_session(opts)
  ensure_setup()
  opts = opts or {}
  local sessions = require('agent_tabs.sessions')
  if opts.session_id then
    for _, tab in ipairs(sessions.list(opts.cwd)) do
      if
        tab.agent == (opts.agent or require('agent_tabs.config').values.default_agent)
        and tab.session_id == opts.session_id
      then
        sessions.select(tab.index, opts.cwd)
        require('agent_tabs.ui').show(opts.cwd)
        return tab
      end
    end
  end
  return M.new_session(opts)
end

function M.fork()
  ensure_setup()
  local sessions = require('agent_tabs.sessions')
  local _, source = sessions.find(vim.b.agent_tabs_id)
  if not source then
    _, source = sessions.current()
  end
  if not source or not source.session_id or source.durable == false then
    vim.notify('There is no saved agent session to fork', vim.log.levels.WARN)
    return
  end
  if source.fork_pending then
    return
  end

  local opts = { agent = source.agent, cwd = source.cwd, title = source.title .. ' (fork)' }
  local function report(err)
    vim.notify('agent-tabs: ' .. tostring(err), vim.log.levels.ERROR)
  end
  source.fork_pending = true
  local ok, err = pcall(require('agent_tabs.terminal').fork, source, function(result)
    if result.code ~= 0 then
      source.fork_pending = nil
      local message = vim.trim(result.stderr or '')
      report(message ~= '' and message or 'Could not fork the agent session')
      return
    end
    opts.session_id = vim.trim(result.stdout or '')
    if opts.session_id == '' then
      source.fork_pending = nil
      report('The agent returned no new session ID')
      return
    end
    local opened, open_error = pcall(M.open_session, opts)
    source.fork_pending = nil
    if not opened then
      report(open_error)
    end
  end)
  if not ok then
    source.fork_pending = nil
    report(err)
  end
end

function M.select(index)
  ensure_setup()
  local tab = require('agent_tabs.sessions').select(index)
  if tab then
    require('agent_tabs.ui').show()
  end
  return tab
end

function M.next()
  ensure_setup()
  local tab = require('agent_tabs.sessions').step(1)
  if tab then
    require('agent_tabs.ui').show()
  end
end

function M.previous()
  ensure_setup()
  local tab = require('agent_tabs.sessions').step(-1)
  if tab then
    require('agent_tabs.ui').show()
  end
end

function M.close(tab_id)
  ensure_setup()
  require('agent_tabs.sessions').close(tab_id)
end

function M.reopen(path)
  ensure_setup()
  local sessions = require('agent_tabs.sessions')
  local tab = sessions.reopen(path)
  if tab then
    sessions.mark_read(tab.id)
    require('agent_tabs.ui').show(path)
  end
  return tab
end

function M.list_sessions(path)
  ensure_setup()
  return require('agent_tabs.sessions').list(path)
end

function M.rpc(payload)
  ensure_setup()
  local action = payload.action
  if action == 'event' then
    return require('agent_tabs.sessions').event(payload.event)
  elseif action == 'new_session' then
    return M.new_session(payload)
  elseif action == 'open_session' then
    return M.open_session(payload)
  elseif action == 'list_sessions' then
    return { tabs = M.list_sessions(payload.cwd) }
  elseif action == 'select_session' then
    local sessions = require('agent_tabs.sessions')
    local tab, err = sessions.select_id(payload.tab_id)
    if not tab then
      error(err)
    end
    require('agent_tabs.ui').show()
    return tab
  end
  error('Unknown action: ' .. tostring(action))
end

function M.rpc_base64(encoded)
  local ok, result = pcall(function()
    local json = vim.base64.decode(encoded)
    return M.rpc(vim.json.decode(json))
  end)
  if ok then
    return vim.json.encode({ ok = true, result = result })
  end
  return vim.json.encode({ ok = false, error = tostring(result) })
end

return M
