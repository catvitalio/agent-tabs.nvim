import WebSocket from 'ws';

export function connectCodex(socket) {
  return new WebSocket(`ws+unix://${socket}:/`, { handshakeTimeout: 2000 });
}

export async function codexRequest(socket, method, params, { releaseFork = false } = {}) {
  const client = connectCodex(socket);
  let fork;
  try {
    return await new Promise((resolve, reject) => {
      const timeout = setTimeout(() => {
        const detail = fork ? ` waiting for Codex to release fork ${fork.id}` : ` calling ${method}`;
        reject(new Error(`Timed out${detail}`));
      }, 15000);
      client.once('close', () => {
        clearTimeout(timeout);
        reject(new Error('Codex App Server disconnected'));
      });
      client.on('error', reject);
      client.once('open', () => client.send(JSON.stringify({
        id: 1, method: 'initialize', params: {
          clientInfo: { name: 'agent-tabs', version: '0.1.0' },
          capabilities: { experimentalApi: true },
        },
      })));
      client.on('message', (raw) => {
        const message = JSON.parse(raw);
        if (fork && message.method === 'thread/closed' && message.params?.threadId === fork.id) {
          resolve(fork.result);
          return;
        }
        if (message.method || ![1, 2, 3].includes(message.id)) return;
        if (message.error) {
          reject(new Error(message.error.message));
        } else if (message.id === 1) {
          client.send(JSON.stringify({ method: 'initialized' }));
          client.send(JSON.stringify({ id: 2, method, params }));
        } else if (message.id === 2 && releaseFork) {
          const id = message.result?.thread?.id;
          if (!id || id === params.threadId) {
            reject(new Error('Codex returned no new thread ID'));
            return;
          }
          fork = { id, result: message.result };
          client.send(JSON.stringify({ id: 3, method: 'thread/unsubscribe', params: { threadId: id } }));
        } else if (message.id === 2) {
          resolve(message.result);
        } else if (fork && message.result?.status === 'notLoaded') {
          resolve(fork.result);
        }
      });
    });
  } finally {
    client.terminate();
  }
}

export async function forkCodexSession(socket, sourceId, cwd) {
  const result = await codexRequest(socket, 'thread/fork', {
    threadId: sourceId,
    cwd,
    excludeTurns: true,
    deferGoalContinuation: true,
    config: { thread_unload_delay_secs: 0 },
  }, { releaseFork: true });
  return result.thread.id;
}
