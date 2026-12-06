import { execFile } from 'node:child_process';
import { promisify } from 'node:util';

const execute = promisify(execFile);

export async function callNvim(payload) {
  const socket = process.env.NVIM;
  if (!socket) {
    throw new Error('NVIM is not set; start the agent from agent-tabs.nvim');
  }

  const encoded = Buffer.from(JSON.stringify(payload)).toString('base64');
  const expression = `luaeval("require('agent_tabs').rpc_base64(_A)", '${encoded}')`;
  const { stdout } = await execute(process.env.NVIM_EXECUTABLE || 'nvim', [
    '--server',
    socket,
    '--remote-expr',
    expression,
  ], { timeout: 10000 });
  const lines = stdout.trim().split('\n');
  const response = JSON.parse(lines.at(-1));
  if (!response.ok) {
    throw new Error(response.error || 'Neovim request failed');
  }
  return response.result;
}
