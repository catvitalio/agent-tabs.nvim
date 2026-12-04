# agent-tabs.nvim

Persistent Kimi Code sessions in Neovim tabs.

agent-tabs.nvim runs each Kimi Code session in its own terminal buffer and presents the sessions as tabs in a floating window. Sessions, tab order, the active tab, and recently closed tabs are restored per project.

## Features

- Persistent, project-local agent tabs backed by real Kimi Code sessions.
- Automatic background restore when Neovim starts, without opening the floating window.
- Built-in `winbar` tabs with mouse selection and drag-and-drop reordering.
- Activity indicators for running agents, context compaction, and unread completed sessions.
- Optional lualine component.
- Ghostty notifications and a compact terminal tab title.
- No UI framework or external daemon required.

## Requirements

- Neovim 0.12 or later, with terminal support.
- A recent [Kimi Code CLI](https://www.kimi.com/code/docs/en/) with MCP and plugin hooks.
- Node.js 20 or later.
- Git.

Optional integrations:

- [Ghostty](https://ghostty.org/) for desktop notifications and terminal titles.
- [lualine.nvim](https://github.com/nvim-lualine/lualine.nvim) for the statusline component.
- [barbar.nvim](https://github.com/romgrk/barbar.nvim) for the default tab highlight palette. It is not a functional dependency; equivalent `Buffer*` highlight groups can be defined by your theme instead.

The repository includes the bundled `sidecar/dist/mcp.js`, so a normal installation does not require `npm install` or a build step. Node.js is still required at runtime for the Kimi MCP server and hooks.

## Installation

Install both the Neovim plugin and the Kimi companion plugin.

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

### 2. Kimi companion plugin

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

Kimi copies local installations into its managed plugin directory. After changing `kimi.plugin.json`, `sidecar/src/*`, `sidecar/dist/mcp.js`, or `skills/*`, reinstall the companion plugin and run `/reload` again. Lua-only Neovim changes do not require companion reinstallation.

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
| `Alt+t` or `Alt+Tab` | Create a new agent |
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
:AgentTabsClose
:AgentTabsReopen
:AgentTabsNext
:AgentTabsPrevious
```

## Persistence

Each project has an independent workspace stored at:

```text
stdpath("state")/agent-tabs/projects/<project-hash>.json
```

The manifest contains the tab order, active tab, closed-tab stack, Kimi session IDs, titles, and ownership information. Conversation history remains in Kimi Code's own session storage.

Closing an agent tab does not delete the underlying Kimi session. Reopening the tab resumes it. A session owned by another running Neovim process is not taken over automatically.

Automatic restore is disabled in headless Neovim so scripts and tests do not unexpectedly launch agents. Set `auto_restore = false` to disable it in interactive sessions as well.

## Configuration

The following example shows the main options with their default values:

```lua
require('agent_tabs').setup({
  auto_restore = true,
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
    only_unfocused = true,
  },
  spinner = {
    interval = 80,
    frames = { '⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏' },
  },
})
```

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

The component is hidden when there is nothing to report. It shows a spinner while any agent is running and a circle when at least one tab has an unread completed session.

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

- Notifications are sent when an agent finishes or fails while its tab is inactive or the agents window is hidden.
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

`sidecar/package-lock.json` is committed for reproducible development builds. `sidecar/dist/mcp.js` is also committed so users can install directly from GitHub without building; include the rebuilt bundle when committing sidecar changes.

Local dependencies, caches, operating-system metadata, and logs are excluded through `.gitignore`.
