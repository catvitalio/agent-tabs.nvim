local M = {}

local defaults = {
  default_agent = 'kimi',
  agent_picker = { 'kimi', 'codex', 'agy' },
  agents = {
    codex = { command = { 'codex' } },
    kimi = {
      command = { 'kimi' },
      resume_args = function(session_id)
        return { '--session', session_id }
      end,
    },
    agy = {
      command = { 'agy', '--no-server' },
      resume_args = function(session_id)
        return { '--conversation', session_id }
      end,
      prompt_args = function(prompt)
        return { '--prompt-interactive', prompt }
      end,
    },
  },
  float = {
    width = 0.9,
    height = 0.85,
    border = 'rounded',
  },
  keymaps = {
    toggle = '<A-Space>',
    new = '<A-t>',
    close = '<A-w>',
    reopen = '<A-S-w>',
    next = '<A-]>',
    previous = '<A-[>',
    select = true,
  },
  spinner = {
    interval = 80,
    frames = { '⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏' },
  },
  notifications = {
    enabled = true,
    on_stop = true,
    on_error = true,
    on_approval = true,
    only_unfocused = true,
  },
  terminal_title = {
    enabled = true,
  },
  auto_restore = true,
  storage_dir = nil,
  project_root = nil,
}

M.values = vim.deepcopy(defaults)

function M.setup(opts)
  M.values = vim.tbl_deep_extend('force', vim.deepcopy(defaults), opts or {})
  return M.values
end

function M.agent(name)
  local agent = M.values.agents[name]
  if not agent then
    error(('Unknown agent: %s'):format(name))
  end
  if not agent.command then
    error(('Agent %s has no command'):format(name))
  end
  return agent
end

function M.root(value)
  if type(M.values.project_root) == 'function' then
    return M.values.project_root(value)
  end
  return M.values.project_root
end

return M
