local config = require('agent_tabs.config')

local M = {}
local plugin_root = vim.fs.dirname(
  vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, 'S').source:sub(2))))
)

local function delete_buffer(buf)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end

  local replacement
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    if not replacement then
      replacement = vim.api.nvim_create_buf(false, true)
      vim.bo[replacement].bufhidden = 'wipe'
    end
    vim.api.nvim_win_set_buf(win, replacement)
  end
  pcall(vim.api.nvim_buf_delete, buf, { force = true })
end

local function command_for(tab)
  local agent = config.agent(tab.agent)
  local command = vim.deepcopy(agent.command)
  if type(command) == 'string' then
    command = { command }
  end
  if tab.agent == 'codex' then
    local args = {
      'node',
      vim.fs.joinpath(plugin_root, 'sidecar/dist/codex.js'),
      tab.session_id or '',
      tab.initial_prompt or '',
      tostring(tab.durable ~= false),
    }
    return vim.list_extend(args, command)
  end
  if tab.session_id then
    if not agent.resume_args then
      error(('Agent %s cannot resume sessions'):format(tab.agent))
    end
    vim.list_extend(command, agent.resume_args(tab.session_id))
  end
  return command
end

local function map(tab, lhs, callback, desc)
  if lhs then
    vim.keymap.set({ 'n', 't' }, lhs, callback, { buffer = tab.buf, desc = desc })
  end
end

local function mappings(tab)
  local keys = config.values.keymaps
  map(tab, keys.toggle, function()
    require('agent_tabs').toggle()
  end, 'Toggle agents')
  map(tab, keys.new, function()
    require('agent_tabs').pick_agent({ cwd = tab.cwd })
  end, 'New agent session')
  map(tab, '<A-Tab>', function()
    require('agent_tabs').new_session({ cwd = tab.cwd, agent = tab.agent })
  end, 'New agent session')
  map(tab, keys.close, function()
    require('agent_tabs').close(tab.id)
  end, 'Close agent tab')
  map(tab, keys.reopen, function()
    require('agent_tabs').reopen()
  end, 'Reopen closed agent')
  map(tab, keys.next, function()
    require('agent_tabs').next()
  end, 'Next agent')
  map(tab, keys.previous, function()
    require('agent_tabs').previous()
  end, 'Previous agent')

  if tab.agent == 'codex' and vim.fn.has('mac') == 1 then
    vim.keymap.set('t', '<D-c>', function()
      M.send(tab, '\27[2;5~')
    end, { buffer = tab.buf, desc = 'Copy Codex selection' })
    vim.keymap.set('x', '<D-c>', '"+y', { buffer = tab.buf, desc = 'Copy selection' })
  end

  if keys.select then
    for index = 1, 9 do
      map(tab, '<A-' .. index .. '>', function()
        require('agent_tabs').select(index)
      end, 'Agent ' .. index)
    end
  end
end

function M.setup()
  local namespace = vim.api.nvim_create_namespace('agent-tabs-input')
  vim.on_key(function(key)
    if vim.api.nvim_get_mode().mode ~= 't' or key == '' then
      return
    end
    local byte = key:byte(1)
    if not ((byte >= 32 and byte <= 126) or byte >= 194) then
      return
    end

    local tab_id = vim.b.agent_tabs_id
    if not tab_id then
      return
    end
    local sessions = require('agent_tabs.sessions')
    local _, tab = sessions.find(tab_id)
    if tab and tab.unread_done then
      sessions.mark_read(tab_id)
    end
  end, namespace)
end

function M.start(tab)
  tab.codex_socket = nil
  delete_buffer(tab.buf)

  local buf = vim.api.nvim_create_buf(false, true)
  tab.buf = buf
  vim.b[buf].agent_tabs_id = tab.id

  local server = vim.v.servername
  if server == '' then
    server = vim.fn.serverstart()
  end

  local command = command_for(tab)
  tab.launch_id = tostring(vim.uv.hrtime())
  local job
  vim.api.nvim_buf_call(buf, function()
    job = vim.fn.jobstart(command, {
      term = true,
      cwd = tab.cwd,
      env = {
        NVIM = server,
        NVIM_EXECUTABLE = vim.v.progpath,
        AGENT_TABS_AGENT = tab.agent,
        AGENT_TABS_LAUNCH_ID = tab.launch_id,
        AGENT_TABS_TAB_ID = tab.id,
        AGENT_TABS_PROJECT_ROOT = tab.cwd,
      },
      on_exit = function(id, code)
        vim.schedule(function()
          if tab.job == id then
            require('agent_tabs.sessions').exited(tab, code)
          end
        end)
      end,
    })
  end)

  if not job or job <= 0 then
    vim.api.nvim_buf_delete(buf, { force = true })
    tab.buf = nil
    error(('Failed to start agent command: %s'):format(table.concat(command, ' ')))
  end

  tab.job = job
  tab.status = 'idle'
  mappings(tab)

  if tab.agent == 'codex' then
    tab.initial_prompt = nil
  elseif tab.initial_prompt then
    local prompt = tab.initial_prompt
    tab.initial_prompt = nil
    vim.defer_fn(function()
      M.send(tab, prompt)
      vim.defer_fn(function()
        M.send(tab, '\r')
      end, 300)
    end, 2500)
  end
end

function M.send(tab, text)
  if tab.job then
    vim.fn.chansend(tab.job, text)
  end
end

function M.fork(tab, callback)
  local command = config.agent(tab.agent).command
  local executable = type(command) == 'table' and command[1] or command
  vim.system({
    'node',
    vim.fs.joinpath(plugin_root, 'sidecar/dist/mcp.js'),
    '--fork-session',
    tab.agent,
    tab.session_id,
    tab.codex_socket or '',
  }, {
    cwd = tab.cwd,
    text = true,
    env = { AGENT_TABS_KIMI_COMMAND = vim.env.AGENT_TABS_KIMI_COMMAND or executable },
  }, vim.schedule_wrap(callback))
end

function M.stop(tab)
  if tab.job then
    pcall(vim.fn.jobstop, tab.job)
    vim.fn.jobwait({ tab.job }, 1000)
    tab.job = nil
  end
  delete_buffer(tab.buf)
  tab.buf = nil
end

return M
