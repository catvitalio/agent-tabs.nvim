local project = require('agent_tabs.project')

local M = {}

local function empty(root)
  return {
    version = 1,
    revision = 0,
    project_root = root,
    active_tab = 1,
    tabs = {},
    closed_tabs = {},
  }
end

function M.load(root)
  local path = project.storage_path(root)
  local file = io.open(path, 'r')
  if not file then
    return empty(root)
  end

  local content = file:read('*a')
  file:close()
  if content == '' then
    return empty(root)
  end

  local ok, decoded = pcall(vim.json.decode, content)
  if not ok or type(decoded) ~= 'table' or type(decoded.tabs) ~= 'table' then
    return empty(root)
  end

  decoded.version = 1
  decoded.revision = tonumber(decoded.revision) or 0
  decoded.project_root = root
  decoded.active_tab = tonumber(decoded.active_tab) or 1
  decoded.closed_tabs = type(decoded.closed_tabs) == 'table' and decoded.closed_tabs or {}
  return decoded
end

local function acquire_lock(path)
  local lock = path .. '.lock'
  local owner = lock .. '/pid'
  local deadline = vim.uv.hrtime() + 3 * 1e9

  while true do
    if vim.uv.fs_mkdir(lock, 448) then
      local file = assert(io.open(owner, 'w'))
      file:write(tostring(vim.uv.os_getpid()))
      file:close()
      return function()
        os.remove(owner)
        vim.uv.fs_rmdir(lock)
      end
    end

    if vim.uv.hrtime() >= deadline then
      local file = io.open(owner, 'r')
      local pid = file and tonumber(file:read('*a'))
      if file then
        file:close()
      end
      if pid and vim.uv.kill(pid, 0) == 0 then
        error('Timed out waiting for the agent-tabs manifest lock')
      end
      os.remove(owner)
      vim.uv.fs_rmdir(lock)
      deadline = vim.uv.hrtime() + 3 * 1e9
    end
    vim.wait(10)
  end
end

function M.save(root, manifest, expected_revision)
  local path = project.storage_path(root)
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  local release = acquire_lock(path)

  local ok, result = pcall(function()
    local current = M.load(root)
    if expected_revision and current.revision ~= expected_revision then
      error('Agent tabs changed in another Neovim instance; restart Neovim to reload them')
    end
    manifest.revision = current.revision + 1

    local temporary = path .. ('.%s.%s.tmp'):format(vim.uv.os_getpid(), vim.uv.hrtime())
    local encoded = vim.json.encode(manifest)
    local file, open_error = io.open(temporary, 'w')
    if not file then
      error(open_error)
    end
    file:write(encoded)
    file:close()

    local renamed, rename_error = vim.uv.fs_rename(temporary, path)
    if not renamed then
      os.remove(temporary)
      error(rename_error)
    end
    return manifest.revision
  end)

  release()
  if not ok then
    error(result)
  end
  return result
end

return M
