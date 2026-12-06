import WebSocket from 'ws';

export function connectCodex(socket) {
  return new WebSocket(`ws+unix://${socket}:/`, { handshakeTimeout: 2000 });
}

export async function codexRequest(socket, method, params) {
  const client = connectCodex(socket);
  try {
    return await new Promise((resolve, reject) => {
      const timeout = setTimeout(() => reject(new Error(`Codex ${method} timed out`)), 15000);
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
        if (message.id !== 1 && message.id !== 2) return;
        if (message.error) {
          reject(new Error(message.error.message));
        } else if (message.id === 1) {
          client.send(JSON.stringify({ method: 'initialized' }));
          client.send(JSON.stringify({ id: 2, method, params }));
        } else {
          resolve(message.result);
        }
      });
    });
  } finally {
    client.terminate();
  }
}
