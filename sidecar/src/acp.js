import { spawn } from 'node:child_process';
import { Readable, Writable } from 'node:stream';
import * as acp from '@agentclientprotocol/sdk/unstable';

export async function forkAcpSession(command, args, sessionId, cwd) {
  const child = spawn(command, args, {
    cwd,
    env: process.env,
    stdio: ['pipe', 'pipe', 'inherit'],
  });
  const timeout = setTimeout(() => child.kill('SIGTERM'), 30000);

  try {
    const stream = acp.ndJsonStream(
      Writable.toWeb(child.stdin),
      Readable.toWeb(child.stdout),
    );
    return await acp.client({ name: 'agent-tabs' }).connectWith(stream, async (context) => {
      const initialized = await context.request(acp.AGENT_METHODS.initialize, {
        protocolVersion: acp.PROTOCOL_VERSION,
        clientCapabilities: {},
        clientInfo: {
          name: 'agent-tabs',
          version: '0.1.0',
        },
      });
      if (!initialized.agentCapabilities.sessionCapabilities?.fork) {
        throw new Error(`This ${command} version does not support session/fork`);
      }
      return await context.request(acp.AGENT_METHODS.session_fork, {
        sessionId,
        cwd,
        mcpServers: [],
      });
    });
  } finally {
    clearTimeout(timeout);
    child.kill('SIGTERM');
  }
}

export async function forkKimiSession(sessionId, cwd) {
  return forkAcpSession(process.env.AGENT_TABS_KIMI_COMMAND || 'kimi', ['acp'], sessionId, cwd);
}

export async function forkAgySession(sessionId, cwd) {
  return forkAcpSession(
    process.env.AGENT_TABS_AGY_COMMAND || 'agy',
    ['acp', '--stdio'],
    sessionId,
    cwd,
  );
}
