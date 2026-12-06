import { McpServer } from '@modelcontextprotocol/sdk/server/mcp.js';
import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js';
import { z } from 'zod';
import { forkKimiSession } from './acp.js';
import { codexRequest } from './codex-rpc.js';
import { callNvim } from './nvim.js';

const agent = process.env.AGENT_TABS_AGENT || 'kimi';

const server = new McpServer({
  name: 'agent-tabs',
  version: '0.1.0',
}, { instructions: 'Use these tools to create, fork, list, or select separate Neovim agent tabs. Only pass an initial prompt when requested by the user.' });

function cwd() {
  return process.env.AGENT_TABS_PROJECT_ROOT || process.cwd();
}

function content(result) {
  const structured = result && typeof result === 'object' ? result : { result };
  return {
    content: [{ type: 'text', text: JSON.stringify(structured) }],
    structuredContent: structured,
  };
}

async function handle(callback) {
  try {
    return content(await callback());
  } catch (error) {
    return {
      isError: true,
      content: [{ type: 'text', text: error.message }],
    };
  }
}

server.registerTool(
  'new_session',
  {
    title: 'New agent tab',
    description: 'Create a fresh agent session in a new Neovim agent tab.',
    inputSchema: {
      cwd: z.string().optional(),
      initial_prompt: z.string().optional(),
    },
  },
  async (input) =>
    handle(() =>
      callNvim({
        action: 'new_session',
        agent,
        cwd: input.cwd || cwd(),
        initial_prompt: input.initial_prompt,
      }),
    ),
);

server.registerTool(
  'fork_session',
  {
    title: 'Fork agent session',
    description:
      'Fork an agent session with its full context and open the fork in a new Neovim agent tab.',
    inputSchema: {
      session_id: z.string().optional(),
      cwd: z.string().optional(),
    },
  },
  async (input) =>
    handle(async () => {
      const root = input.cwd || cwd();
      let sourceId = input.session_id;
      let sourceTitle = agent;
      if (!sourceId) {
        const listed = await callNvim({ action: 'list_sessions', cwd: root });
        const source = listed.tabs.find((tab) => tab.id === process.env.AGENT_TABS_TAB_ID);
        if (!source?.session_id) {
          throw new Error('The current agent tab has no persisted session id yet');
        }
        sourceId = source.session_id;
        sourceTitle = source.title;
      }
      const sessionId = agent === 'codex'
        ? (await codexRequest(process.env.AGENT_TABS_CODEX_SOCKET, 'thread/fork', {
          threadId: sourceId, cwd: root, excludeTurns: true,
        })).thread.id
        : (await forkKimiSession(sourceId, root)).sessionId;
      return await callNvim({
        action: 'open_session',
        agent,
        cwd: root,
        session_id: sessionId,
        title: `${sourceTitle} (fork)`,
      });
    }),
);

server.registerTool(
  'list_sessions',
  {
    title: 'List agent tabs',
    description: 'List Neovim agent tabs for the current project.',
    inputSchema: { cwd: z.string().optional() },
  },
  async (input) => handle(() => callNvim({ action: 'list_sessions', cwd: input.cwd || cwd() })),
);

server.registerTool(
  'select_session',
  {
    title: 'Select agent tab',
    description: 'Focus an existing Neovim agent tab by its local tab id.',
    inputSchema: { tab_id: z.string() },
  },
  async (input) => handle(() => callNvim({ action: 'select_session', tab_id: input.tab_id })),
);

await server.connect(new StdioServerTransport());
