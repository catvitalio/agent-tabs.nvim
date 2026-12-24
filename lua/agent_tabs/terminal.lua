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
  if tab.initial_prompt and agent.prompt_args then
    vim.list_extend(command, agent.prompt_args(tab.initial_prompt))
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

local function watch_codex_dialogs(tab, buf)
  local sessions = require('agent_tabs.sessions')
  local launch_id = tab.launch_id
  local plan_pending = false
  local plan_seen = false
  local check_scheduled = false
  local plan_title = 'Implement this plan?'

  local function event(name, fields)
    sessions.event(vim.tbl_extend('force', {
      tab_id = tab.id,
      launch_id = launch_id,
      hook_event_name = name,
    }, fields or {}))
  end

  local function set_dialog(id, pending)
    event('DialogState', { dialog_id = id, pending = pending })
  end

  local function check_plan()
    if not plan_pending or check_scheduled then
      return
    end
    check_scheduled = true
    vim.defer_fn(function()
      check_scheduled = false
      if not vim.api.nvim_buf_is_valid(buf) or tab.launch_id ~= launch_id then
        return
      end
      local first = math.max(0, vim.api.nvim_buf_line_count(buf) - vim.o.lines)
      for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, first, -1, false)) do
        if vim.trim(line) == plan_title then
          plan_seen = true
          return
        end
      end
      if plan_seen then
        plan_pending = false
        plan_seen = false
        set_dialog('plan', false)
      end
    end, 50)
  end

  vim.api.nvim_buf_attach(buf, false, { on_lines = check_plan })
  vim.api.nvim_create_autocmd('TermRequest', {
    buffer = buf,
    callback = function(args)
      local sequence = args.data.sequence
      if sequence == '\027]9;Plan mode prompt: ' .. plan_title then
        plan_pending = true
        set_dialog('plan', true)
        event('ApprovalRequested')
        check_plan()
        return
      end

      local status = sequence:match('^\027%]7501;(.*)$')
      if not status then
        return
      end
      local fields = {}
      for key, value in status:gmatch('([^:=]+)=([^:]+)') do
        fields[key] = value
      end
      if fields.app == 'codex' or fields.state == 'clear' then
        set_dialog('terminal/' .. (fields.id or 'session'), fields.state == 'blocked')
      end
    end,
  })
end

function M.start(tab)
  tab.codex_socket = nil
  tab.dialogs = nil
  tab.waiting_for_input = false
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
  local ok, job_or_err = pcall(vim.api.nvim_buf_call, buf, function()
    return vim.fn.jobstart(command, {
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

  if not ok or not job_or_err or job_or_err <= 0 then
    delete_buffer(buf)
    tab.buf = nil
    if not ok then
      error(job_or_err)
    end
    error(('Failed to start agent command: %s'):format(table.concat(command, ' ')))
  end

  local job = job_or_err

  tab.job = job
  tab.status = 'idle'
  mappings(tab)
  require('agent_tabs.links').attach(tab, buf)

  if tab.agent == 'codex' then
    tab.initial_prompt = nil
    watch_codex_dialogs(tab, buf)
  elseif tab.initial_prompt and config.agent(tab.agent).prompt_args then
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
  local env = {}
  if tab.agent == 'kimi' then
    env.AGENT_TABS_KIMI_COMMAND = vim.env.AGENT_TABS_KIMI_COMMAND or executable
  elseif tab.agent == 'agy' then
    env.AGENT_TABS_AGY_COMMAND = vim.env.AGENT_TABS_AGY_COMMAND or executable
  end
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
    env = env,
  }, vim.schedule_wrap(callback))
end

function M.show_error(tab, err)
  delete_buffer(tab.buf)
  local buf = vim.api.nvim_create_buf(false, true)
  tab.buf = buf
  tab.job = nil
  tab.status = 'error'
  tab.start_error = tostring(err)
  vim.b[buf].agent_tabs_id = tab.id

  local lines = {
    '',
    ('Failed to start %s'):format(tab.agent),
    '',
  }
  for _, line in ipairs(vim.split(tab.start_error, '\n', { plain = true })) do
    table.insert(lines, line)
  end
  vim.list_extend(lines, {
    '',
    'Alt+w: close tab',
    'Alt+t: new agent',
  })

  vim.api.nvim_buf_set_lines(buf, 0, -1, true, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = 'hide'
  vim.bo[buf].filetype = 'agent-tabs-error'
  mappings(tab)
  return buf
end

function M.stop(tab)
  local job = tab.job
  local buf = tab.buf
  tab.job = nil
  tab.buf = nil
  if job then
    pcall(vim.fn.jobstop, job)
  end
  delete_buffer(buf)
end

return M
