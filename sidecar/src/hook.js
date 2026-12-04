import { callNvim } from './nvim.js';

let input = '';
for await (const chunk of process.stdin) {
  input += chunk;
}

if (process.env.AGENT_TABS_TAB_ID) {
  try {
    const event = JSON.parse(input);
    event.tab_id = process.env.AGENT_TABS_TAB_ID;
    await callNvim({ action: 'event', event });
  } catch (error) {
    console.error(`agent-tabs hook: ${error.message}`);
  }
}
