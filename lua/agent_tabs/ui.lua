local config = require('agent_tabs.config')
local sessions = require('agent_tabs.sessions')

local M = {
  win = nil,
  root = nil,
  previous_win = nil,
  empty_buf = nil,
  timer = nil,
  frame = 1,
  hitboxes = {},
  drag_tab_id = nil,
}

local function visible()
  return M.win and vim.api.nvim_win_is_valid(M.win)
end

local function border_size(border)
  if not border or border == 'none' then
    return 0, 0
  end
  if border == 'shadow' then
    return 1, 1
  end
  return 2, 2
end

local function dimensions()
  local border = config.values.float.border
  local bw, bh = border_size(border)
  local top = (
    vim.o.showtabline == 2 or (vim.o.showtabline == 1 and #vim.api.nvim_list_tabpages() > 1)
  )
      and 1
    or 0
  local bottom = vim.o.cmdheight
    + (
      (
          vim.o.laststatus >= 2 or (
            vim.o.laststatus == 1 and #vim.api.nvim_tabpage_list_wins(0) > 1
          )
        )
        and 1
      or 0
    )
  local columns = math.max(20, vim.o.columns)
  local lines = math.max(10, vim.o.lines - top - bottom)
  local outer_width =
    math.min(columns, math.max(20 + bw, math.floor(columns * config.values.float.width)))
  local outer_height =
    math.min(lines, math.max(5 + bh, math.floor(lines * config.values.float.height)))
  return {
    relative = 'editor',
    row = top + math.floor((lines - outer_height) / 2),
    col = math.floor((columns - outer_width) / 2),
    width = math.max(1, outer_width - bw),
    height = math.max(1, outer_height - bh),
    style = 'minimal',
    border = border,
    title = ' Agents ',
    title_pos = 'center',
  }
end

local function stop_timer()
  if M.timer then
    M.timer:stop()
    M.timer:close()
    M.timer = nil
  end
end

local function empty_buffer()
  if M.empty_buf and vim.api.nvim_buf_is_valid(M.empty_buf) then
    return M.empty_buf
  end

  local buf = vim.api.nvim_create_buf(false, true)
  M.empty_buf = buf
  vim.api.nvim_buf_set_lines(buf, 0, -1, true, {
    '',
    'No agents',
    '',
    'Alt+t: new agent',
    'Alt+Shift+w: reopen closed agent',
  })
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = 'hide'
  vim.bo[buf].filetype = 'agent-tabs-empty'

  local keys = config.values.keymaps
  local function map(lhs, callback, desc)
    if lhs then
      vim.keymap.set('n', lhs, callback, { buffer = buf, desc = desc })
    end
  end
  map(keys.new, function()
    require('agent_tabs').pick_agent({ cwd = M.root })
  end, 'New agent session')
  map('<A-Tab>', function()
    require('agent_tabs').new_session({ cwd = M.root })
  end, 'New agent session')
  map(keys.reopen, function()
    require('agent_tabs').reopen(M.root)
  end, 'Reopen closed agent')
  map(keys.close, function() end, 'Close agent tab')
  return buf
end

local function escape(value)
  return tostring(value):gsub('%%', '%%%%'):gsub('[\r\n]', ' ')
end

local function truncate(value, width)
  local text = escape(value)
  if vim.fn.strdisplaywidth(text) <= width then
    return text
  end
  if width <= 1 then
    return '…'
  end

  local length = vim.fn.strchars(text) - 1
  local result = vim.fn.strcharpart(text, 0, length)
  while length > 0 and vim.fn.strdisplaywidth(result) > width - 1 do
    length = length - 1
    result = vim.fn.strcharpart(text, 0, length)
  end
  return result .. '…'
end

local function tab_item(tab, active)
  local state = active and 'Current' or 'Inactive'
  local icon = ''
  local icon_hl = 'Buffer' .. state .. 'Mod'
  if tab.waiting_for_input then
    icon = '?'
    icon_hl = 'WarningMsg'
  elseif tab.status == 'running' or tab.status == 'starting' then
    local frames = config.values.spinner.frames
    icon = frames[((M.frame - 1) % #frames) + 1]
    icon_hl = 'AgentTabsSpinner'
  elseif tab.unread_done then
    icon = '●'
  end

  local text = truncate(tab.title, 28)
  local width = 1
    + vim.fn.strdisplaywidth(text)
    + (icon ~= '' and vim.fn.strdisplaywidth(icon) + 1 or 0)
  return {
    active = active,
    state = state,
    icon = icon,
    icon_hl = icon_hl,
    left = '▎',
    padding = 1,
    title = text,
    title_width = vim.fn.strdisplaywidth(text),
    width = width,
  }
end

local function render_item(item, max_width)
  if max_width and max_width < item.width then
    local fixed = item.width - item.title_width
    if max_width <= fixed then
      local result = ('%%#Buffer%sSign#▎'):format(item.state)
      if max_width > 1 then
        result = result .. ('%%#Buffer%s#%s'):format(item.state, string.rep(' ', max_width - 1))
      end
      return result
    end

    local copy = vim.tbl_extend('force', {}, item)
    copy.title = truncate(copy.title, max_width - fixed)
    return render_item(copy)
  end

  local result = ('%%#Buffer%sSign#%s'):format(item.state, item.left)
    .. ('%%#Buffer%s#%s'):format(item.state, string.rep(' ', item.padding))
  if item.icon ~= '' then
    result = result .. ('%%#%s#%s '):format(item.icon_hl, item.icon)
  end
  return result
    .. ('%%#Buffer%s#%s%s'):format(item.state, item.title, string.rep(' ', item.padding))
end

local function clickable(index, value)
  return ("%%%d@v:lua.require'agent_tabs.ui'.mouse_click@%s%%X"):format(index, value)
end

local function tabline(workspace)
  if #workspace.tabs == 1 and not workspace.tabs[1].waiting_for_input then
    return ''
  end

  local available = vim.api.nvim_win_get_width(M.win)
  local count = #workspace.tabs
  local items = {}
  local base_total = 0
  for index, tab in ipairs(workspace.tabs) do
    items[index] = tab_item(tab, index == workspace.active)
    base_total = base_total + items[index].width
  end

  local remaining = math.max(0, available - base_total)
  local padding = math.max(1, math.min(4, math.floor(math.floor(remaining / count) / 2)))
  local total = 1
  for _, item in ipairs(items) do
    item.padding = padding
    item.width = item.width + padding * 2
    total = total + item.width
  end

  local first, last = 1, count
  if total > available then
    first, last = workspace.active, workspace.active
    local function fits(left, right)
      local width = (left > 1 and 1 or 0) + 1
      for index = left, right do
        width = width + items[index].width
      end
      return width <= available
    end

    if not fits(first, last) then
      local item = items[first]
      local fixed = item.width - item.title_width
      local arrows = (first > 1 and 1 or 0) + 1
      item.title = truncate(item.title, math.max(1, available - fixed - arrows))
      item.title_width = vim.fn.strdisplaywidth(item.title)
      item.width = fixed + item.title_width
    end

    local changed = true
    while changed do
      changed = false
      if first > 1 and fits(first - 1, last) then
        first = first - 1
        changed = true
      end
      if last < count and fits(first, last + 1) then
        last = last + 1
        changed = true
      end
    end
  end

  local used = (first > 1 and 1 or 0) + 1
  for index = first, last do
    used = used + items[index].width
  end

  local parts = {}
  local hitboxes = {}
  local column = first > 1 and 2 or 1
  if first > 1 then
    table.insert(parts, '%#BufferCurrentSign#❮')
  end
  for index = first, last do
    table.insert(parts, clickable(index, render_item(items[index])))
    table.insert(hitboxes, {
      index = index,
      first = column,
      last = column + items[index].width - 1,
    })
    column = column + items[index].width
  end
  if last < count then
    local width = available - used
    if width > 0 then
      table.insert(parts, clickable(last + 1, render_item(items[last + 1], width)))
      table.insert(hitboxes, {
        index = last + 1,
        first = column,
        last = column + width - 1,
      })
    end
    table.insert(parts, '%#BufferCurrentSign#❯')
  else
    table.insert(parts, '%#BufferInactiveSign#▎')
  end
  table.insert(parts, '%#BufferTabpageFill#%=')
  M.hitboxes = hitboxes
  return table.concat(parts, '')
end

local function hovered_tab()
  local ok, pos = pcall(vim.fn.getmousepos)
  if not ok or pos.winid ~= M.win or pos.line ~= 0 then
    return
  end

  for _, hitbox in ipairs(M.hitboxes) do
    if pos.wincol >= hitbox.first and pos.wincol <= hitbox.last then
      return hitbox.index
    end
  end
end

function M.mouse_click(index, _, button)
  if button ~= 'l' or not visible() then
    return
  end

  local tab = sessions.select(index, M.root)
  if tab then
    M.show(M.root)
  end
end

local function mouse_drag()
  local index = hovered_tab()
  if not index then
    return
  end

  if not M.drag_tab_id then
    local workspace = sessions.workspace(M.root)
    local tab = workspace.tabs[index]
    if tab then
      M.drag_tab_id = tab.id
      sessions.select(index, M.root)
    end
  else
    sessions.move(M.drag_tab_id, index)
  end
end

local function mouse_release()
  M.drag_tab_id = nil
end

local function sync_timer(workspace)
  local running = false
  for _, tab in ipairs(workspace.tabs) do
    if not tab.waiting_for_input and (tab.status == 'running' or tab.status == 'starting') then
      running = true
      break
    end
  end

  if visible() and running and not M.timer then
    M.timer = vim.uv.new_timer()
    M.timer:start(config.values.spinner.interval, config.values.spinner.interval, function()
      M.frame = M.frame + 1
      vim.schedule(M.render)
    end)
  elseif (not visible() or not running) and M.timer then
    stop_timer()
  end
end

function M.render(workspace)
  if not visible() then
    stop_timer()
    return
  end
  if workspace and workspace.root ~= M.root then
    return
  end

  local current = sessions.workspace(M.root)
  local tab = current.tabs[current.active]
  if not tab then
    local buf = empty_buffer()
    if vim.api.nvim_win_get_buf(M.win) ~= buf then
      vim.api.nvim_win_set_buf(M.win, buf)
    end
    vim.wo[M.win].winbar = ''
    stop_timer()
    return
  end

  sessions.ensure(tab)
  if vim.api.nvim_win_get_buf(M.win) ~= tab.buf then
    vim.api.nvim_win_set_buf(M.win, tab.buf)
  end
  vim.wo[M.win].winbar = tabline(current)
  sync_timer(current)
end

function M.show(path)
  local workspace, tab = sessions.current(path)
  if not visible() then
    M.previous_win = vim.api.nvim_get_current_win()
  end
  M.root = workspace.root
  local buf
  if tab then
    sessions.ensure(tab)
    buf = tab.buf
  else
    buf = empty_buffer()
  end

  if visible() then
    vim.api.nvim_win_set_buf(M.win, buf)
    vim.api.nvim_win_set_config(M.win, dimensions())
  else
    M.win = vim.api.nvim_open_win(buf, true, dimensions())
    vim.wo[M.win].number = false
    vim.wo[M.win].relativenumber = false
    vim.wo[M.win].signcolumn = 'no'
    vim.wo[M.win].cursorline = false
    vim.wo[M.win].scrolloff = 0
    vim.wo[M.win].winhighlight =
      'Normal:NormalFloat,FloatBorder:FloatBorder,WinBar:BufferTabpageFill,WinBarNC:BufferTabpageFill'
  end

  M.render(workspace)
  if tab and vim.api.nvim_get_current_win() == M.win then
    vim.schedule(function()
      if visible() and vim.api.nvim_get_current_win() == M.win then
        vim.cmd.startinsert()
      end
    end)
  end
end

function M.hide()
  local win = M.win
  M.win = nil
  M.root = nil
  M.hitboxes = {}
  M.drag_tab_id = nil
  stop_timer()
  if win and vim.api.nvim_win_is_valid(win) then
    vim.api.nvim_win_close(win, true)
  end
  if M.previous_win and vim.api.nvim_win_is_valid(M.previous_win) then
    vim.api.nvim_set_current_win(M.previous_win)
  end
  M.previous_win = nil
end

function M.toggle()
  if visible() then
    M.hide()
  else
    M.show()
  end
end

function M.is_visible()
  return visible()
end

function M.setup()
  local mouse_handlers = {}
  for _, prefix in ipairs({ '', '2-', '3-', '4-' }) do
    local drag = vim.api.nvim_replace_termcodes('<' .. prefix .. 'LeftDrag>', true, true, true)
    local release =
      vim.api.nvim_replace_termcodes('<' .. prefix .. 'LeftRelease>', true, true, true)
    mouse_handlers[drag] = mouse_drag
    mouse_handlers[release] = mouse_release
  end
  vim.on_key(function(key)
    local handler = mouse_handlers[key]
    if handler then
      handler()
    end
  end, vim.api.nvim_create_namespace('agent-tabs-mouse'))

  local group = vim.api.nvim_create_augroup('AgentTabsUi', { clear = true })
  vim.api.nvim_create_autocmd('WinClosed', {
    group = group,
    callback = function(args)
      if tonumber(args.match) == M.win then
        M.win = nil
        M.root = nil
        M.hitboxes = {}
        M.drag_tab_id = nil
        stop_timer()
      end
    end,
  })
  vim.api.nvim_create_autocmd('VimResized', {
    group = group,
    callback = function()
      if visible() then
        vim.api.nvim_win_set_config(M.win, dimensions())
      end
    end,
  })
  vim.api.nvim_create_autocmd('VimLeavePre', {
    group = group,
    callback = stop_timer,
  })
end

return M
