import { spawn } from 'node:child_process';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { callNvim } from './nvim.js';

async function readStdin() {
  let input = '';
  for await (const chunk of process.stdin) {
    input += chunk;
  }
  return input;
}

async function fetchConversationTitle(conversationId) {
  const address = process.env.ANTIGRAVITY_LS_ADDRESS;
  const token = process.env.ANTIGRAVITY_CSRF_TOKEN;
  if (!address || !token || !conversationId) {
    return { title: undefined, hasTitle: false };
  }

  try {
    const response = await fetch(
      `http://${address}/product.v1.ConversationService/GetConversation`,
      {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'Connect-Protocol-Version': '1',
          'x-antigravity-csrf-token': token,
        },
        body: JSON.stringify({ conversationId }),
        signal: AbortSignal.timeout(2500),
      },
    );
    if (!response.ok) {
      return { title: undefined, hasTitle: false };
    }
    const data = await response.json();
    const conv = data?.conversation ?? data;
    const annotated =
      typeof conv?.annotations?.title === 'string' ? conv.annotations.title.trim() : '';
    const summary = typeof conv?.state?.summary === 'string' ? conv.state.summary.trim() : '';
    return {
      title: annotated || summary || undefined,
      hasTitle: annotated !== '',
    };
  } catch {
    return { title: undefined, hasTitle: false };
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
  if (!conversationId || !process.env.ANTIGRAVITY_LS_ADDRESS || !process.env.ANTIGRAVITY_CSRF_TOKEN) {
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
    const { title, hasTitle } = await fetchConversationTitle(conversationId);
    if (title && (hasTitle || title !== initialTitle)) {
      await emit({
        hook_event_name: 'TitleChanged',
        session_id: conversationId,
        session_title: title,
      });
      if (hasTitle) {
        return;
      }
      initialTitle = title;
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
      const { title } = await fetchConversationTitle(conversationId);
      await emit({
        hook_event_name: 'SessionStart',
        session_id: conversationId,
        session_title: title,
        session_preview: preview,
      });
    } else if (hookEvent === 'PreInvocation' && payload.invocationNum === 0) {
      const { title } = await fetchConversationTitle(conversationId);
      await emit({
        hook_event_name: 'TurnStarted',
        session_id: conversationId,
        session_title: title,
        session_preview: preview,
      });
    } else if (hookEvent === 'Stop') {
      const { title, hasTitle } = await fetchConversationTitle(conversationId);
      await emit({
        hook_event_name: mapStopEvent(payload.terminationReason),
        session_id: conversationId,
        session_title: title,
        session_preview: preview,
      });
      if (!hasTitle) {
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
