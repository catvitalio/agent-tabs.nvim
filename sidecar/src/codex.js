import { spawn } from 'node:child_process';
import { mkdtemp, rm, stat } from 'node:fs/promises';
import { createServer } from 'node:http';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { setTimeout as delay } from 'node:timers/promises';
import { WebSocketServer } from 'ws';
import { codexRequest, connectCodex } from './codex-rpc.js';
import { callNvim } from './nvim.js';

let [sessionId, prompt, durable, executable, ...flags] = process.argv.slice(2);
const directory = await mkdtemp('/tmp/agent-tabs-');
const backendSocket = join(directory, 'backend');
const frontendSocket = join(directory, 'tui');
const projectRoot = process.env.AGENT_TABS_PROJECT_ROOT || process.cwd();
const mcpEnv = {
  NVIM: process.env.NVIM,
  NVIM_EXECUTABLE: process.env.NVIM_EXECUTABLE,
  AGENT_TABS_TAB_ID: process.env.AGENT_TABS_TAB_ID,
  AGENT_TABS_PROJECT_ROOT: projectRoot,
  AGENT_TABS_AGENT: 'codex',
  AGENT_TABS_CODEX_SOCKET: backendSocket,
};
const mcp = {
  command: process.execPath,
  args: [join(dirname(fileURLToPath(import.meta.url)), 'mcp.js')],
  env: mcpEnv,
};
const mcpConfig = [
  'command=' + JSON.stringify(mcp.command),
  'args=' + JSON.stringify(mcp.args),
  'env={' + Object.entries(mcp.env).filter(([, value]) => value !== undefined)
    .map(([key, value]) => key + '=' + JSON.stringify(value)).join(',') + '}',
].join(',');
const server = createServer();
const proxy = new WebSocketServer({ server });
let backend;
let tui;
let stopping = false;
let events = Promise.resolve();
let activeId;
const connections = new Set();
const approvalMethods = new Set([
  'item/commandExecution/requestApproval',
  'item/fileChange/requestApproval',
  'item/permissions/requestApproval',
  'item/tool/requestUserInput',
  'mcpServer/elicitation/request',
]);
const pendingApprovals = new Set();

function event(name, fields = {}) {
  const payload = {
    tab_id: process.env.AGENT_TABS_TAB_ID,
    launch_id: process.env.AGENT_TABS_LAUNCH_ID,
    hook_event_name: name,
    ...fields,
  };
  events = events.then(() => callNvim({ action: 'event', event: payload })).catch((error) => {
    console.error(`agent-tabs: ${error.message}`);
  });
}

function observe(message, pending) {
  if (message.method === 'serverRequest/resolved') {
    pendingApprovals.delete(message.params?.requestId);
  } else if (message.id != null && approvalMethods.has(message.method)) {
    if (!pendingApprovals.has(message.id)) {
      pendingApprovals.add(message.id);
      event('ApprovalRequested');
    }
    return;
  }

  const method = message.method ?? pending.get(message.id);
  if (!message.method) pending.delete(message.id);
  const thread = message.result?.thread;
  if (thread && ['thread/start', 'thread/resume', 'thread/fork'].includes(method)) {
    activeId = thread.id;
    event('SessionStart', {
      session_id: activeId, session_title: thread.name || thread.preview,
      durable: method !== 'thread/start',
      codex_socket: backendSocket,
    });
    return;
  }
  const params = message.params;
  if (!params || !activeId || params.threadId !== activeId) return;
  if (method === 'thread/name/updated') {
    event('TitleChanged', { session_title: params.threadName || params.name });
  } else if (method === 'turn/started') {
    event('TurnStarted');
  } else if (method === 'turn/completed') {
    const name = { completed: 'Stop', failed: 'StopFailure', interrupted: 'Interrupt' }[params.turn.status];
    if (name) event(name);
  } else if (['item/started', 'item/completed'].includes(method)) {
    const item = params.item;
    if (item.type === 'contextCompaction') {
      event(method === 'item/started' ? 'PreCompact' : 'PostCompact');
    } else if (method === 'item/completed' && item.type === 'userMessage') {
      event('SessionPersisted', {
        durable: true, session_preview: item.content.find(({ type }) => type === 'text')?.text,
      });
    } else if (method === 'item/completed' && item.type === 'agentMessage' &&
      item.delivery === 'async' && item.questions?.length > 0) {
      event('ApprovalRequested');
    }
  }
}

async function stop(code) {
  if (stopping) return;
  stopping = true;
  process.exitCode = code;
  tui?.kill();
  backend?.kill();
  for (const connection of connections) connection.terminate();
  proxy.close();
  server.close();
  await rm(directory, { recursive: true, force: true });
}

function fail(error) {
  if (!stopping) console.error(`agent-tabs Codex: ${error.message}`);
  void stop(1);
}

for (const signal of ['SIGHUP', 'SIGINT', 'SIGTERM']) {
  process.on(signal, () => void stop(0));
}
server.on('error', fail);
proxy.on('connection', (frontend) => {
  const upstream = connectCodex(backendSocket);
  connections.add(frontend);
  connections.add(upstream);
  const pending = new Map();
  const queued = [];
  upstream.on('open', () => {
    for (const data of queued.splice(0)) upstream.send(data);
  });
  upstream.on('message', (data) => {
    observe(JSON.parse(data), pending);
    if (frontend.readyState === 1) frontend.send(data.toString());
  });
  frontend.on('message', (data) => {
    const request = JSON.parse(data);
    if (request.method && request.id !== undefined) pending.set(request.id, request.method);
    const message = request.method === 'thread/list' && request.params?.cwd == null
      ? JSON.stringify({ ...request, params: { ...request.params, cwd: projectRoot } })
      : data.toString();
    if (upstream.readyState === 1) upstream.send(message);
    else if (upstream.readyState === 0) queued.push(message);
  });
  for (const [connection, peer] of [[frontend, upstream], [upstream, frontend]]) {
    connection.on('error', fail);
    connection.on('close', () => {
      connections.delete(connection);
      peer.terminate();
    });
  }
});

try {
  backend = spawn(executable, ['-c', 'thread_unload_delay_secs=0', '-c', `mcp_servers.agent-tabs={${mcpConfig}}`,
    'app-server', '--listen', `unix://${backendSocket}`], {
    stdio: ['ignore', 'ignore', 'inherit'],
  });
  backend.on('error', fail);
  backend.on('exit', (code) => {
    if (!stopping) fail(new Error(`App Server exited (${code})`));
  });

  for (let attempt = 0; !stopping; attempt++) {
    try {
      if ((await stat(backendSocket)).isSocket()) break;
    } catch (error) {
      if (error.code !== 'ENOENT') throw error;
    }
    if (attempt === 200) throw new Error('App Server did not open its socket');
    await delay(50);
  }
  if (!stopping && sessionId && durable === 'false') {
    try {
      await codexRequest(backendSocket, 'thread/read', { threadId: sessionId });
    } catch (error) {
      if (!/thread not loaded|not found|no rollout|not materialized|not persisted/i.test(error.message)) throw error;
      sessionId = '';
    }
  }
  if (!stopping) {
    await new Promise((resolve, reject) => {
      server.once('error', reject);
      server.listen(frontendSocket, resolve);
    });
  }
  if (!stopping) {
    const args = [
      '--remote', `unix://${frontendSocket}`,
      '-c', 'tui.notifications=["plan-mode-prompt"]',
      '-c', 'tui.notification_method="osc9"',
      '-c', 'tui.notification_condition="always"',
    ];
    if (sessionId) args.push('resume', ...flags, sessionId);
    else args.push(...flags);
    if (prompt) args.push('--', prompt);
    tui = spawn(executable, args, { stdio: 'inherit' });
    tui.on('error', fail);
    tui.on('exit', async (code) => {
      await events;
      await stop(code ?? 1);
    });
  }
} catch (error) {
  fail(error);
}
