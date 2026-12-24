# agent-tabs.nvim

Persistent Antigravity CLI (`agy`), Kimi Code, and Codex sessions in Neovim tabs.

agent-tabs.nvim runs each agent session in its own terminal buffer and presents the sessions as tabs in a floating window. Sessions, tab order, the active tab, and recently closed tabs are restored per project.

## Features

- Persistent, project-local agent tabs backed by native agent sessions.
- Automatic background restore when Neovim starts, without opening the floating window.
- Built-in `winbar` tabs with mouse selection and drag-and-drop reordering.
- Activity indicators for running agents, context compaction, dialogs awaiting input (`ask_question` in `agy`, approvals/prompts in Codex), and unread completed sessions.
- Clickable links inside agent terminals (OSC 8 hyperlinks, URLs, and local file paths): local files open directly in Neovim buffers at the referenced line; external URLs open via `vim.ui.open`.
- Optional lualine component.
- Ghostty notifications and a compact terminal tab title.
- No UI framework or external daemon required.

## Requirements

- Neovim 0.12 or later, with terminal support.
- [Antigravity CLI (`agy`)](https://antigravity.google/) with plugin hooks and ACP support for `agy` tabs.
- [Kimi Code CLI](https://www.kimi.com/code/docs/en/) with MCP and plugin hooks for Kimi tabs.
- Codex CLI 0.174.0 or a compatible version with App Server and Unix-socket remote TUI support for Codex tabs.
- Node.js 20 or later.
- Git.

Optional integrations:

- [Ghostty](https://ghostty.org/) for desktop notifications and terminal titles.
- [lualine.nvim](https://github.com/nvim-lualine/lualine.nvim) for the statusline component.
- [barbar.nvim](https://github.com/romgrk/barbar.nvim) for the default tab highlight palette. It is not a functional dependency; equivalent `Buffer*` highlight groups can be defined by your theme instead.

The repository includes the bundles in `sidecar/dist/`, so a normal installation does not require `npm install` or a build step. Node.js is required at runtime for the MCP server, Antigravity and Kimi hooks, and Codex bridge.

## Installation

Install the Neovim plugin. If you use Antigravity CLI (`agy`) or Kimi, also install the companion plugin in the corresponding CLI. Codex tabs start a local App Server and register the agent-tabs MCP server for that process.

### 1. Neovim plugin

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  'catvitalio/agent-tabs.nvim',
  event = 'UIEnter',
  config = function()
    require('agent_tabs').setup()
  end,
}
```

For a local checkout, use `dir` instead of the repository name:

```lua
{
  'catvitalio/agent-tabs.nvim',
  dir = '/path/to/agent-tabs.nvim',
  event = 'UIEnter',
  config = function()
    require('agent_tabs').setup()
  end,
}
```

The `UIEnter` event enables automatic session restoration. Avoid loading the plugin only on `:AgentTabs*` commands if you want sessions to restore at startup.

### 2. Antigravity CLI (`agy`) companion plugin

Run in your shell:

```sh
agy plugin install https://github.com/catvitalio/agent-tabs.nvim
```

For a local checkout:

```sh
agy plugin install /path/to/agent-tabs.nvim
```

`agy` copies the plugin into `~/.gemini/config/plugins/agent-tabs`. After changing `plugin.json`, `hooks.json`, `mcp_config.json`, `sidecar/src/*`, `sidecar/dist/mcp.js`, or `skills/*`, reinstall the companion plugin. Lua-only Neovim changes do not require reinstallation.

The companion plugin provides:

- Session persistence, resume tracking, generated conversation titles, and activity state through `agy` lifecycle hooks (`SessionStart`, `PreInvocation`, `Stop`).
- Input-waiting indicator (`?`) and notification when `ask_question` prompts the user.
- MCP tools that let `agy` create, fork, list, and select agent tabs.

By default, `agy` tabs run `agy --no-server` so each tab's embedded language server inherits the tab's Neovim RPC environment variables.

### 3. Kimi companion plugin

Inside Kimi Code, run:

```text
/plugins install https://github.com/catvitalio/agent-tabs.nvim
/reload
```

For a local checkout:

```text
/plugins install /path/to/agent-tabs.nvim
/reload
```

Kimi copies local installations into its managed plugin directory. After changing `kimi.plugin.json`, `commands/*`, `sidecar/src/*`, `sidecar/dist/mcp.js`, or `skills/*`, reinstall the companion plugin and run `/reload` again. Lua-only Neovim changes do not require companion reinstallation.

The companion plugin provides:

- Session titles and activity state through Kimi hooks.
- Running status during context compaction.
- MCP tools that let Kimi create, fork, list, and select agent tabs.

Restart Neovim after the first installation.

## Usage

Open Neovim in a project. Existing tabs resume in the background; the agents window stays hidden until requested. If there are no saved tabs, press `Alt+Space` to create the first agent.

### Keymaps

These keymaps are active inside the agents window:

| Key | Action |
| --- | --- |
| `Alt+Space` | Show or hide the agents window |
| `Alt+t` | Choose an agent for a new tab |
| `Alt+Tab` | Create an agent directly |
| `Alt+w` | Close the current agent tab without closing the agents window |
| `Alt+Shift+w` | Reopen the most recently closed agent |
| `Alt+]` / `Alt+[` | Select the next / previous agent |
| `Alt+1` … `Alt+9` | Select an agent by position |

`Alt+Tab` is not remapped in ordinary file buffers by this plugin.

Mouse support:

- Click a tab to select it.
- Drag a tab to reorder it. The new order is persisted immediately.

### Commands

```vim
:AgentTabsToggle
:AgentTabsNew
:AgentTabsFork
:AgentTabsClose
:AgentTabsReopen
:AgentTabsNext
:AgentTabsPrevious
```

`:AgentTabsFork` copies the current Antigravity (`agy`), Codex, or Kimi conversation into a new agent tab. From terminal mode, press `Ctrl-\` followed by `Ctrl-n` to enter Neovim Normal mode and run the command. In `agy` and Kimi, the companion plugin's MCP `fork_session` tool also opens the fork in a new tab (in Kimi, `/agent-tabs:fork-tab` invokes it directly).

### Links

Inside an agent terminal, hovering over a link highlights it with `AgentTabsLinkHover`, and clicking (or pressing `gx` in Normal mode) opens it:

- `file://` URLs (including `#L10`, `#L10-L20`, `#L10C5`) and existing local file paths (`path/to/file.lua:42`) hide the agents window and open the file in Neovim at the target line.
- External URLs (`https://...`, `bear://...`, etc.) and OSC 8 hyperlinks open via `vim.ui.open`.

## Persistence

Each project has an independent workspace stored at:

```text
stdpath("state")/agent-tabs/projects/<project-hash>.json
```

The manifest contains the tab order, active tab, closed-tab stack, agent types, session IDs, titles, and ownership information. Conversation history remains in each agent's own session storage. Codex may defer persisting an empty conversation. When that conversation has no saved history, its tab can restore with a fresh empty session.

Closing an agent tab does not delete the underlying agent session. Reopening the tab resumes it. A session owned by another running Neovim process is not taken over automatically.

In Codex tabs, `/resume` defaults to sessions recorded at the project's root directory. Codex allows one writer per conversation. If you also use the standalone CLI, setting `thread_unload_delay_secs = 0` at the top level of the Codex config releases idle conversations as soon as the last client disconnects. Restart the managed App Server when convenient for the change to take effect there.

Automatic restore is disabled in headless Neovim so scripts and tests do not unexpectedly launch agents. Set `auto_restore = false` to disable it in interactive sessions as well.

## Configuration

The following example shows the main options with their default values:

```lua
require('agent_tabs').setup({
  auto_restore = true,
  default_agent = 'kimi',
  agent_picker = { 'kimi', 'codex', 'agy' },
  float = {
    width = 0.9,
    height = 0.85,
    border = 'rounded',
  },
  terminal_title = {
    enabled = true,
  },
  notifications = {
    enabled = true,
    on_stop = true,
    on_error = true,
    on_approval = true,
    only_unfocused = true,
  },
  spinner = {
    interval = 80,
    frames = { '⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏' },
  },
})
```

`agent_picker` controls which agents appear in the Alt+t dialog and in what order. With one configured agent, Alt+t opens its tab immediately.

See [`lua/agent_tabs/config.lua`](lua/agent_tabs/config.lua) for keymap customization, custom project roots, storage paths, and agent command definitions.

## Lualine

Add the component to any statusline section:

```lua
local agent_tabs = require('agent_tabs.lualine')

require('lualine').setup({
  sections = {
    lualine_z = {
      {
        agent_tabs.component,
        color = agent_tabs.color,
      },
    },
  },
})
```

The component is hidden when there is nothing to report. It shows `?` when a Codex tab is waiting for input, a spinner while an agent is running, and a circle when a tab has an unread completed session. The waiting tab also displays `?` in its tab label.

Colors:

- `AgentTabsSpinner` controls the spinner in tabs and lualine.
- `BufferCurrentMod` / `BufferInactiveMod` control the unread circle in tabs.
- The lualine component falls back to `BufferCurrentMod` for the unread circle.

Example spinner highlight:

```lua
vim.api.nvim_set_hl(0, 'AgentTabsSpinner', { fg = '#6a8cbc' })
```

## Ghostty

With the default configuration, agent-tabs.nvim uses terminal escape sequences supported by Ghostty:

- Notifications are sent when an agent finishes or fails, or when Codex requests confirmation, input, or approval to implement a plan. With `notifications.only_unfocused = true`, they are sent when the agent tab, its Neovim window, or Neovim itself is out of focus.
- The terminal tab title is `<folder_name> ●` while any agent is running, `<folder_name> ○` for an unread completion, and `<folder_name>` otherwise.
- Notifications use OSC 9; titles use the standard terminal title sequence supported by Ghostty.

Set `notifications.enabled = false` or `terminal_title.enabled = false` to disable either integration. Other terminals may ignore these sequences.

## Development

Clone the repository and install sidecar dependencies only when working on the sidecar:

```sh
git clone https://github.com/catvitalio/agent-tabs.nvim.git
cd agent-tabs.nvim/sidecar
npm ci
npm run check
npm run build
```

Lua checks:

```sh
stylua --check lua plugin
selene lua plugin
```

`sidecar/package-lock.json` is committed for reproducible development builds. The bundles in `sidecar/dist/` are also committed so users can install directly from GitHub without building; include the rebuilt bundle when committing sidecar changes.

Local dependencies, caches, operating-system metadata, and logs are excluded through `.gitignore`.
