local M = {}
local hover_ns = vim.api.nvim_create_namespace('agent-tabs-link-hover')

local function blend_channel(bg, fg, shift, amount)
  local b = bit.band(bit.rshift(bg, shift), 255)
  local f = bit.band(bit.rshift(fg, shift), 255)
  return math.floor(b + (f - b) * amount + 0.5)
end

local function blend_color(bg, fg, amount)
  local r = blend_channel(bg, fg, 16, amount)
  local g = blend_channel(bg, fg, 8, amount)
  local b = blend_channel(bg, fg, 0, amount)
  return r * 65536 + g * 256 + b
end

local function ensure_highlight()
  local existing = vim.api.nvim_get_hl(0, { name = 'AgentTabsLinkHover', link = false })
  if next(existing) ~= nil then
    return
  end
  local normal = vim.api.nvim_get_hl(0, { name = 'Normal', link = false })
  local bg
  if normal.bg and normal.fg then
    bg = blend_color(normal.bg, normal.fg, 0.08)
  else
    bg = vim.api.nvim_get_hl(0, { name = 'Visual', link = false }).bg
  end
  vim.api.nvim_set_hl(0, 'AgentTabsLinkHover', { bg = bg })
end

local function url_decode(value)
  return (value:gsub('%%(%x%x)', function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

local function trim_trailing(text)
  return (text:gsub('[%.,;:%]\'"`>]+$', ''))
end

local function split_location(raw)
  local path, line, col = raw:match('^(.-)#L(%d+)%-L%d+$')
  if not path then
    path, line, col = raw:match('^(.-)#L(%d+)C(%d+)$')
  end
  if not path then
    path, line = raw:match('^(.-)#L(%d+)$')
  end
  if not path then
    path, line, col = raw:match('^(.-):(%d+):(%d+)$')
  end
  if not path then
    path, line = raw:match('^(.-):(%d+)$')
  end
  return path or raw, tonumber(line), tonumber(col)
end

local function parse_file_target(raw, cwd)
  local is_file_uri = false
  local value = raw
  if value:match('^file://') then
    is_file_uri = true
    value = value:gsub('^file://localhost', ''):gsub('^file://', '')
  end

  local path, line, col = split_location(value)
  if is_file_uri then
    path = url_decode(path)
  else
    path = path:gsub('^~', vim.env.HOME or '~')
    if not path:match('^/') then
      path = vim.fs.joinpath(cwd or vim.fn.getcwd(), path)
    end
  end

  local stat = vim.uv.fs_stat(path)
  if not stat then
    return nil
  end
  if stat.type == 'directory' and not is_file_uri then
    return nil
  end
  return { path = path, line = line, col = col }
end

local function extract_uri_at(line, col)
  local init = 1
  while true do
    local first, last = line:find('[a-zA-Z][a-zA-Z0-9+.-]*://[^%s"\'<>%)]+', init)
    if not first then
      return nil
    end
    local uri = trim_trailing(line:sub(first, last))
    local uri_last = first + #uri - 1
    if col >= first and col <= uri_last then
      return uri, first, uri_last
    end
    init = last + 1
  end
end

local function extract_osc8_at(line, col, labels)
  local best_uri, best_first, best_last
  local best_len = 0
  for label, uri in pairs(labels) do
    if #label > best_len then
      local init = 1
      while true do
        local first, last = line:find(label, init, true)
        if not first then
          break
        end
        if col >= first and col <= last then
          best_uri = uri
          best_first = first
          best_last = last
          best_len = #label
          break
        end
        init = first + 1
      end
    end
  end
  return best_uri, best_first, best_last
end

local function extract_token_at(line, col)
  if col < 1 or col > #line then
    return nil
  end
  if line:sub(col, col):match('%s') then
    return nil
  end
  local first = col
  while first > 1 and not line:sub(first - 1, first - 1):match('[%s"\'<>%(%)%[%]{}]') do
    first = first - 1
  end
  local last = col
  while last < #line and not line:sub(last + 1, last + 1):match('[%s"\'<>%(%)%[%]{}]') do
    last = last + 1
  end
  local token = trim_trailing(line:sub(first, last))
  if token == '' then
    return nil
  end
  return token, first, first + #token - 1
end

local function open_file(file)
  require('agent_tabs.ui').hide()
  vim.schedule(function()
    vim.cmd.edit(vim.fn.fnameescape(file.path))
    if file.line then
      local total = vim.api.nvim_buf_line_count(0)
      local row = math.max(1, math.min(file.line, total))
      local col = math.max(0, (file.col or 1) - 1)
      pcall(vim.api.nvim_win_set_cursor, 0, { row, col })
      vim.cmd('normal! zz')
    end
  end)
end

local function resolve_at(buf, tab, labels, lnum, col)
  if not vim.api.nvim_buf_is_valid(buf) or lnum < 1 then
    return nil
  end
  local line = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1]
  if not line or line == '' then
    return nil
  end

  local target, first, last = extract_uri_at(line, col)
  if not target then
    target, first, last = extract_osc8_at(line, col, labels)
  end
  if not target then
    target, first, last = extract_token_at(line, col)
  end
  if not target or target == '' then
    return nil
  end

  local span = { lnum = lnum, start_col = first - 1, end_col = last }
  local file = parse_file_target(target, tab.cwd)
  if file then
    span.kind = 'file'
    span.file = file
    return span
  end

  if target:match('^[a-zA-Z][a-zA-Z0-9+.-]*://') then
    span.kind = 'uri'
    span.uri = target
    return span
  end
  return nil
end

local function open_resolved(resolved)
  if resolved.kind == 'file' then
    open_file(resolved.file)
  elseif resolved.kind == 'uri' then
    vim.ui.open(resolved.uri)
  end
end

local function slice_cells(line, start_col, end_col)
  local chars = vim.fn.strchars(line)
  local col = 0
  local parts = {}
  for i = 0, chars - 1 do
    local ch = vim.fn.strcharpart(line, i, 1)
    local w = vim.fn.strdisplaywidth(ch)
    if col >= start_col and col < end_col then
      table.insert(parts, ch)
    end
    col = col + w
    if col >= end_col then
      break
    end
  end
  return table.concat(parts)
end

local function record_osc8(buf, state, pending, end_cursor)
  if not pending or not pending.uri or pending.uri == '' then
    return
  end
  if not end_cursor or not pending.cursor or end_cursor[1] ~= pending.cursor[1] then
    return
  end
  local start_col = pending.cursor[2] or 0
  local end_col = end_cursor[2] or 0
  if end_col <= start_col then
    return
  end

  local row = pending.cursor[1]
  vim.schedule(function()
    if not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    local total = vim.api.nvim_buf_line_count(buf)
    local win = vim.fn.bufwinid(buf)
    local height = win ~= -1 and vim.api.nvim_win_get_height(win) or 0
    local lnum = height > 0 and (math.max(0, total - height) + row) or row
    if lnum < 1 or lnum > total then
      lnum = row
    end
    local line = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1]
    if not line then
      return
    end
    local label = vim.trim(slice_cells(line, start_col, end_col))
    if label == '' then
      return
    end
    if not state.labels[label] then
      table.insert(state.order, label)
      if #state.order > 200 then
        local oldest = table.remove(state.order, 1)
        state.labels[oldest] = nil
      end
    end
    state.labels[label] = pending.uri
  end)
end

function M.attach(tab, buf)
  vim.o.mousemoveevent = true
  ensure_highlight()
  local state = {
    labels = {},
    order = {},
    pending = nil,
    hover = nil,
  }

  local function clear_hover()
    if state.hover and vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_clear_namespace(buf, hover_ns, 0, -1)
    end
    state.hover = nil
  end

  local function set_hover(resolved)
    if not resolved then
      clear_hover()
      return
    end
    if
      state.hover
      and state.hover.lnum == resolved.lnum
      and state.hover.start_col == resolved.start_col
      and state.hover.end_col == resolved.end_col
    then
      return
    end
    if not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    vim.api.nvim_buf_clear_namespace(buf, hover_ns, 0, -1)
    local ok =
      pcall(vim.api.nvim_buf_set_extmark, buf, hover_ns, resolved.lnum - 1, resolved.start_col, {
        end_col = resolved.end_col,
        hl_group = 'AgentTabsLinkHover',
        priority = 200,
      })
    if ok then
      state.hover = {
        lnum = resolved.lnum,
        start_col = resolved.start_col,
        end_col = resolved.end_col,
      }
    else
      state.hover = nil
    end
  end

  vim.api.nvim_create_autocmd({ 'BufLeave', 'WinLeave' }, {
    buffer = buf,
    callback = clear_hover,
  })

  vim.api.nvim_create_autocmd('TermRequest', {
    buffer = buf,
    callback = function(args)
      local seq = args.data and args.data.sequence
      if type(seq) ~= 'string' then
        return
      end
      local uri = seq:match('^\027%]8;[^;]*;(.*)$')
      if not uri then
        return
      end
      if uri ~= '' then
        state.pending = { uri = uri, cursor = args.data.cursor }
      else
        record_osc8(buf, state, state.pending, args.data.cursor)
        state.pending = nil
      end
    end,
  })

  local function mouse_target()
    local ok, pos = pcall(vim.fn.getmousepos)
    if not ok or pos.winid == 0 or pos.line < 1 then
      return nil
    end
    if vim.api.nvim_win_get_buf(pos.winid) ~= buf then
      return nil
    end
    return resolve_at(buf, tab, state.labels, pos.line, pos.column)
  end

  vim.keymap.set({ 'n', 't' }, '<MouseMove>', function()
    local resolved = mouse_target()
    vim.schedule(function()
      set_hover(resolved)
    end)
    return '<MouseMove>'
  end, { buffer = buf, expr = true, desc = 'Highlight link on hover' })

  vim.keymap.set({ 'n', 't' }, '<LeftMouse>', function()
    local resolved = mouse_target()
    if resolved then
      vim.schedule(function()
        open_resolved(resolved)
      end)
      return ''
    end
    return '<LeftMouse>'
  end, { buffer = buf, expr = true, desc = 'Open link on click' })

  for _, lhs in ipairs({ '<D-LeftMouse>', '<C-LeftMouse>', '<M-LeftMouse>' }) do
    vim.keymap.set({ 'n', 't' }, lhs, function()
      local resolved = mouse_target()
      if resolved then
        open_resolved(resolved)
      end
    end, { buffer = buf, desc = 'Open link under mouse' })
  end

  vim.keymap.set('n', 'gx', function()
    local cursor = vim.api.nvim_win_get_cursor(0)
    local resolved = resolve_at(buf, tab, state.labels, cursor[1], cursor[2] + 1)
    if resolved then
      open_resolved(resolved)
    end
  end, { buffer = buf, desc = 'Open link under cursor' })
end

return M
