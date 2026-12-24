---
name: agent-tabs
description: Manage persistent Neovim tabs for agent sessions (Kimi, Codex, Antigravity). Use when the user asks to create a session with new context, fork the current session with the same context, list agent tabs, or switch between them.
---

Use the `agent-tabs` MCP tools for session and tab operations.

- For a fresh context, call `new_session`. Pass `initial_prompt` only when the user provided an initial task or context for the new session.
- For an exact copy of the current conversation, call `fork_session` without `session_id`; the tool resolves the current tab automatically.
- To inspect available tabs, call `list_sessions`.
- To switch tabs, call `select_session` with the local tab id returned by `list_sessions`.

Do not use `/new` or `/fork` when the user expects a separate Neovim tab. Those commands operate inside the agent TUI and do not create an agent-tabs tab.
