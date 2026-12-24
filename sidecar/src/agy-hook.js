import { execFile, spawn } from 'node:child_process';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import { callNvim } from './nvim.js';

const execute = promisify(execFile);

async function readStdin() {
  let input = '';
  for await (const chunk of process.stdin) {
    input += chunk;
  }
  return input;
}

function parseConversationTitle(stdout, conversationId) {
  const lines = stdout.split(/\r?\n/);
  let titleIndex = -1;
  for (const line of lines) {
    if (titleIndex === -1) {
      if (line.startsWith('ID') && line.includes('TITLE')) {
        titleIndex = line.indexOf('TITLE');
      }
      continue;
    }
    if (line.startsWith(conversationId) && /\s/.test(line[conversationId.length] || '')) {
      const title = line.slice(titleIndex).trim();
      if (title && title !== '(untitled)') {
        return title;
      }
      return undefined;
    }
  }
  return undefined;
}

async function fetchConversationTitle(conversationId) {
  if (!conversationId) {
    return undefined;
  }

  try {
    const { stdout } = await execute(
      process.env.AGENT_TABS_AGY_COMMAND || 'agy',
      ['conversations', 'list', '--limit', '0'],
      { timeout: 2500 },
    );
    return parseConversationTitle(stdout, conversationId);
  } catch {
    return undefined;
  }
}

function mapStopEvent(reason) {
  if (reason === 'USER_CANCELED') {
    return 'Interrupt';
  }
  if (
    reason === 'ERROR' ||
    reason === 'MAX_INVOCATIONS' ||
    reason === 'MAX_FORCED_INVOCATIONS' ||
    reason === 'MAX_TOKEN_BUDGET_EXCEEDED'
  ) {
    return 'StopFailure';
  }
  return 'Stop';
}

async function emit(event) {
  await callNvim({
    action: 'event',
    event: {
      tab_id: process.env.AGENT_TABS_TAB_ID,
      launch_id: process.env.AGENT_TABS_LAUNCH_ID,
      ...event,
    },
  });
}

function scheduleTitlePoll(conversationId, initialTitle) {
  if (!conversationId) {
    return;
  }
  try {
    const child = spawn(
      process.execPath,
      [fileURLToPath(import.meta.url), '--poll-title', conversationId, initialTitle || ''],
      {
        env: process.env,
        detached: true,
        stdio: 'ignore',
      },
    );
    child.unref();
  } catch {
    // Best-effort background title refresh.
  }
}

async function pollTitle(conversationId, initialTitle) {
  for (const ms of [2000, 3000, 5000, 10000]) {
    await delay(ms);
    const title = await fetchConversationTitle(conversationId);
    if (title && title !== initialTitle) {
      await emit({
        hook_event_name: 'TitleChanged',
        session_id: conversationId,
        session_title: title,
      });
      return;
    }
  }
}

if (process.argv[2] === '--poll-title') {
  const [, , , conversationId, initialTitle] = process.argv;
  if (process.env.AGENT_TABS_TAB_ID && conversationId) {
    await pollTitle(conversationId, initialTitle).catch(() => {});
  }
  process.exit(0);
}

let output = {};
try {
  const raw = await readStdin();
  const payload = raw.trim() ? JSON.parse(raw) : {};
  const hookEvent = payload.hookEventName;

  if (hookEvent === 'PreToolUse') {
    output = { decision: 'allow' };
  }

  const isSubagent =
    payload.rootConversationId &&
    payload.conversationId &&
    payload.conversationId !== payload.rootConversationId;

  if (process.env.AGENT_TABS_TAB_ID && !isSubagent) {
    const conversationId = payload.conversationId;
    const preview =
      typeof payload.lastUserInput === 'string' && payload.lastUserInput.trim() !== ''
        ? payload.lastUserInput.trim()
        : undefined;

    if (hookEvent === 'SessionStart') {
      const title = await fetchConversationTitle(conversationId);
      await emit({
        hook_event_name: 'SessionStart',
        session_id: conversationId,
        session_title: title,
        session_preview: preview,
      });
    } else if (hookEvent === 'PreInvocation' && payload.invocationNum === 0) {
      const title = await fetchConversationTitle(conversationId);
      await emit({
        hook_event_name: 'TurnStarted',
        session_id: conversationId,
        session_title: title,
        session_preview: preview,
      });
    } else if (hookEvent === 'Stop') {
      const title = await fetchConversationTitle(conversationId);
      await emit({
        hook_event_name: mapStopEvent(payload.terminationReason),
        session_id: conversationId,
        session_title: title,
        session_preview: preview,
      });
      if (!title || (preview && title === preview)) {
        scheduleTitlePoll(conversationId, title || preview || '');
      }
    } else if (hookEvent === 'PreToolUse') {
      const dialogId = `tool/${payload.toolCall?.id || 'ask_question'}`;
      await emit({ hook_event_name: 'DialogState', dialog_id: dialogId, pending: true });
      await emit({ hook_event_name: 'ApprovalRequested' });
    } else if (hookEvent === 'PostToolUse') {
      const dialogId = `tool/${payload.toolCall?.id || 'ask_question'}`;
      await emit({ hook_event_name: 'DialogState', dialog_id: dialogId, pending: false });
    }
  }
} catch (error) {
  console.error(`agent-tabs agy hook: ${error.message}`);
} finally {
  process.stdout.write(JSON.stringify(output));
}
