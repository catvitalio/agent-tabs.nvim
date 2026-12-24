local config = require('agent_tabs.config')
local notifications = require('agent_tabs.notifications')
local project = require('agent_tabs.project')
local store = require('agent_tabs.store')

local M = {
  workspaces = {},
  current_root = nil,
  listeners = {},
  counter = 0,
}

local function new_id()
  M.counter = M.counter + 1
  local seed = ('%s:%s:%s:%s'):format(vim.uv.hrtime(), vim.uv.os_getpid(), M.counter, math.random())
  return vim.fn.sha256(seed):sub(1, 20)
end

local function notify(workspace)
  for _, listener in ipairs(M.listeners) do
    listener(workspace)
  end
end

local function view(tab)
  return {
    id = tab.id,
    agent = tab.agent,
    session_id = tab.session_id,
    durable = tab.durable,
    title = tab.title,
    cwd = tab.cwd,
    status = tab.status,
    unread_done = tab.unread_done == true,
  }
end

local function save(workspace)
  local manifest = {
    version = 1,
    project_root = workspace.root,
    active_tab = 1,
    tabs = {},
    closed_tabs = {},
  }

  local active = workspace.tabs[workspace.active]
  for _, tab in ipairs(workspace.tabs) do
    if tab.session_id or tab.agent == 'codex' then
      local data = view(tab)
      data.owner_pid = tab.owner_pid
      data.owner_socket = tab.owner_socket
      table.insert(manifest.tabs, data)
      if tab == active then
        manifest.active_tab = #manifest.tabs
      end
    end
  end

  for _, tab in ipairs(workspace.closed) do
    local data = view(tab)
    data.restore_index = tab.restore_index
    table.insert(manifest.closed_tabs, data)
  end

  workspace.revision = store.save(workspace.root, manifest, workspace.revision)
end

function M.subscribe(listener)
  table.insert(M.listeners, listener)
  return function()
    local index = vim.fn.index(M.listeners, listener)
    if index >= 0 then
      table.remove(M.listeners, index + 1)
    end
  end
end

function M.workspace(path)
  local root = project.root(path)
  M.current_root = root
  if M.workspaces[root] then
    return M.workspaces[root]
  end

  local manifest = store.load(root)
  local workspace = {
    root = root,
    revision = manifest.revision,
    tabs = {},
    closed = {},
    active = manifest.active_tab or 1,
  }

  for _, data in ipairs(manifest.tabs) do
    if
      type(data) == 'table'
      and ((type(data.session_id) == 'string' and data.session_id ~= '') or data.agent == 'codex')
    then
      table.insert(workspace.tabs, {
        id = type(data.id) == 'string' and data.id or new_id(),
        agent = data.agent or 'kimi',
        durable = data.durable,
        session_id = data.session_id,
        title = data.title or data.agent or config.values.default_agent,
        cwd = data.cwd or root,
        status = 'idle',
        unread_done = data.unread_done == true,
        owner_pid = tonumber(data.owner_pid),
        owner_socket = data.owner_socket,
      })
    end
  end

  for _, data in ipairs(manifest.closed_tabs) do
    if
      type(data) == 'table'
      and ((type(data.session_id) == 'string' and data.session_id ~= '') or data.agent == 'codex')
    then
      table.insert(workspace.closed, {
        agent = data.agent or 'kimi',
        durable = data.durable,
        session_id = data.session_id,
        title = data.title or data.agent or config.values.default_agent,
        unread_done = data.unread_done == true,
        restore_index = tonumber(data.restore_index),
      })
    end
  end

  workspace.active = math.max(1, math.min(workspace.active, #workspace.tabs))
  M.workspaces[root] = workspace
  return workspace
end

function M.current(path)
  local workspace = M.workspace(path)
  return workspace, workspace.tabs[workspace.active]
end

function M.list(path)
  local workspace = M.workspace(path)
  local result = {}
  for index, tab in ipairs(workspace.tabs) do
    local item = view(tab)
    item.index = index
    item.active = index == workspace.active
    table.insert(result, item)
  end
  return result
end

function M.find(tab_id)
  for _, workspace in pairs(M.workspaces) do
    for index, tab in ipairs(workspace.tabs) do
      if tab.id == tab_id then
        return workspace, tab, index
      end
    end
  end
end

function M.mark_read(tab_id)
  local workspace, tab = M.find(tab_id)
  if not tab or not tab.unread_done then
    return
  end

  tab.unread_done = false
  save(workspace)
  notify(workspace)
end

function M.ensure(tab)
  if tab.buf and vim.api.nvim_buf_is_valid(tab.buf) and (tab.job or tab.start_error) then
    return
  end

  local workspace = M.find(tab.id)
  local pid = vim.uv.os_getpid()
  if tab.owner_pid and tab.owner_pid ~= pid and vim.uv.kill(tab.owner_pid, 0) == 0 then
    error(('Session %s is attached to another Neovim process'):format(tab.session_id or tab.id))
  end

  tab.start_error = nil
  tab.owner_pid = pid
  tab.owner_socket = vim.v.servername
  save(workspace)
  local ok, err = pcall(require('agent_tabs.terminal').start, tab)
  if not ok then
    tab.owner_pid = nil
    tab.owner_socket = nil
    save(workspace)
    error(err)
  end
end

function M.ensure_buf(tab)
  local ok, err = pcall(M.ensure, tab)
  if not ok then
    require('agent_tabs.terminal').show_error(tab, err)
  end
  return tab.buf
end

function M.restore(path)
  local workspace = M.workspace(path)
  local restored = 0
  local errors = {}
  for _, tab in ipairs(workspace.tabs) do
    if not (tab.buf and vim.api.nvim_buf_is_valid(tab.buf) and (tab.job or tab.start_error)) then
      local ok, err = pcall(M.ensure, tab)
      if ok then
        restored = restored + 1
      else
        require('agent_tabs.terminal').show_error(tab, err)
        table.insert(errors, ('%s: %s'):format(tab.title, err))
      end
    end
  end
  if restored > 0 then
    notify(workspace)
  end
  return restored, errors
end

function M.create(opts)
  opts = opts or {}
  local workspace = M.workspace(opts.cwd)
  local agent = opts.agent or config.values.default_agent
  config.agent(agent)

  local tab = {
    id = new_id(),
    agent = agent,
    session_id = opts.session_id,
    title = opts.title or agent,
    cwd = workspace.root,
    status = 'starting',
    unread_done = false,
    initial_prompt = opts.initial_prompt,
  }

  table.insert(workspace.tabs, tab)
  workspace.active = #workspace.tabs
  save(workspace)
  M.ensure(tab)
  notify(workspace)
  return view(tab)
end

function M.select(index, path)
  local workspace = M.workspace(path)
  local tab = workspace.tabs[index]
  if not tab then
    return
  end

  workspace.active = index
  tab.unread_done = false
  save(workspace)
  M.ensure_buf(tab)
  notify(workspace)
  return view(tab)
end

function M.move(tab_id, target_index)
  local workspace, tab, index = M.find(tab_id)
  if not tab then
    return nil, 'Unknown tab: ' .. tostring(tab_id)
  end

  target_index = math.max(1, math.min(target_index, #workspace.tabs))
  if index == target_index then
    return view(tab)
  end

  table.remove(workspace.tabs, index)
  table.insert(workspace.tabs, target_index, tab)
  workspace.active = target_index
  save(workspace)
  notify(workspace)
  return view(tab)
end

function M.select_id(tab_id)
  local workspace, _, index = M.find(tab_id)
  if not workspace then
    return nil, 'Unknown tab: ' .. tostring(tab_id)
  end
  M.current_root = workspace.root
  return M.select(index, workspace.root)
end

function M.step(direction)
  local workspace, tab = M.current()
  if not tab then
    return
  end
  local count = #workspace.tabs
  local index = ((workspace.active - 1 + direction) % count) + 1
  return M.select(index, workspace.root)
end

function M.close(tab_id)
  local workspace, tab, index
  if tab_id then
    workspace, tab, index = M.find(tab_id)
  else
    workspace = M.workspace()
    index = workspace.active
    tab = workspace.tabs[index]
  end
  if not tab then
    return
  end

  local closed = view(tab)
  closed.restore_index = index
  require('agent_tabs.terminal').stop(tab)
  table.remove(workspace.tabs, index)
  table.insert(workspace.closed, closed)
  workspace.active = math.max(1, math.min(workspace.active, #workspace.tabs))
  save(workspace)
  notify(workspace)
end

function M.reopen(path)
  local workspace = M.workspace(path)
  local closed = table.remove(workspace.closed)
  if not closed then
    return
  end

  local tab = {
    id = new_id(),
    agent = closed.agent,
    session_id = closed.session_id,
    durable = closed.durable,
    title = closed.title,
    cwd = workspace.root,
    status = 'idle',
    unread_done = closed.unread_done,
  }
  local index = math.min(closed.restore_index or #workspace.tabs + 1, #workspace.tabs + 1)
  table.insert(workspace.tabs, index, tab)
  workspace.active = index
  save(workspace)
  M.ensure_buf(tab)
  notify(workspace)
  return view(tab)
end

function M.exited(tab, code)
  tab.status = 'exited'
  tab.dialogs = nil
  tab.waiting_for_input = false
  tab.exit_code = code
  tab.job = nil
  tab.codex_socket = nil
  tab.owner_pid = nil
  tab.owner_socket = nil
  local workspace = M.find(tab.id)
  if workspace then
    local ok, err = pcall(save, workspace)
    if not ok then
      vim.notify(tostring(err), vim.log.levels.ERROR)
    end
    notify(workspace)
  end
end

function M.event(payload)
  local workspace, tab = M.find(payload.tab_id)
  if not tab then
    return { ignored = true, reason = 'unknown_tab' }
  end

  if payload.launch_id and payload.launch_id ~= tab.launch_id then
    return { ignored = true, reason = 'stale_launch' }
  end

  local event = payload.hook_event_name
  if event == 'ApprovalRequested' then
    notifications.event(workspace, tab, event)
    return view(tab)
  end
  if event == 'DialogState' then
    if type(payload.dialog_id) ~= 'string' or type(payload.pending) ~= 'boolean' then
      return { ignored = true, reason = 'invalid_dialog' }
    end
    tab.dialogs = tab.dialogs or {}
    tab.dialogs[payload.dialog_id] = payload.pending or nil
    local waiting = next(tab.dialogs) ~= nil
    if waiting ~= (tab.waiting_for_input == true) then
      tab.waiting_for_input = waiting
      notify(workspace)
    end
    return view(tab)
  end

  if type(payload.session_id) == 'string' and payload.session_id ~= '' then
    if tab.session_id and tab.session_id ~= payload.session_id then
      tab.title = tab.agent
    end
    tab.session_id = payload.session_id
  end

  if type(payload.session_title) == 'string' and payload.session_title ~= '' then
    tab.title = payload.session_title
  end

  if tab.title == tab.agent and type(payload.session_preview) == 'string' then
    tab.title = vim.fn.strcharpart(vim.trim(payload.session_preview):gsub('%s+', ' '), 0, 60)
    if tab.title == '' then
      tab.title = tab.agent
    end
  end

  if payload.durable ~= nil then
    tab.durable = payload.durable
  end
  if event == 'TitleChanged' or event == 'SessionPersisted' then
    save(workspace)
    notify(workspace)
    return view(tab)
  elseif event == 'SessionStart' then
    tab.session_id = payload.session_id
    tab.codex_socket = payload.codex_socket
    tab.turn_active = false
    tab.compacting = false
    tab.status = 'idle'
  elseif event == 'TurnStarted' then
    tab.turn_active = true
    tab.status = 'running'
  elseif event == 'PreCompact' then
    tab.compacting = true
    tab.status = 'running'
  elseif event == 'PostCompact' then
    tab.compacting = false
    tab.status = tab.turn_active and 'running' or 'idle'
  elseif event == 'Stop' then
    tab.turn_active = false
    tab.compacting = false
    tab.status = 'idle'
    tab.unread_done = true
  elseif event == 'StopFailure' then
    tab.turn_active = false
    tab.compacting = false
    tab.status = 'error'
    tab.unread_done = true
  elseif event == 'Interrupt' then
    tab.turn_active = false
    tab.compacting = false
    tab.status = 'idle'
  elseif event == 'SessionEnd' then
    tab.turn_active = false
    tab.compacting = false
    tab.status = 'exited'
  else
    return { ignored = true, reason = 'unsupported_event' }
  end

  save(workspace)
  notify(workspace)
  notifications.event(workspace, tab, event)
  return view(tab)
end

return M
