local config = require('agent_tabs.config')

local M = {}

local function normalize(path)
  local expanded = vim.fn.fnamemodify(path, ':p')
  local real = vim.uv.fs_realpath(expanded)
  local normalized = vim.fs.normalize(real or expanded)
  if normalized == '/' then
    return normalized
  end
  return (normalized:gsub('/+$', ''))
end

function M.root(path)
  local configured = config.root(path)
  if type(configured) == 'string' then
    return normalize(configured)
  end

  local source = path and normalize(path) or vim.fn.getcwd()
  local root = vim.fs.root(source, '.git') or source
  return normalize(root)
end

function M.storage_path(root)
  local base = config.values.storage_dir
    or vim.fs.joinpath(vim.fn.stdpath('state'), 'agent-tabs', 'projects')
  return vim.fs.joinpath(base, vim.fn.sha256(root) .. '.json')
end

return M
