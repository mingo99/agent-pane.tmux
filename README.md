# agent-pane.tmux

> Agent task tracker, notification system, and fzf pane navigator for tmux.

Tracks AI agent task lifecycle (running -> done/failed), provides unread/watch markers per pane/window, and bundles matching fzf popups for live panes and saved Claude Code sessions.

## Features

- **Task tracking** — Watch pane commands and track running/done/failed state
- **Unread markers** — Per-pane and per-window "has new output" flags
- **Input pending** — Detects when an agent is waiting for user input
- **Focus-aware clearing** — Unread markers auto-clear when pane/window is selected
- **fzf pane navigator** — Browse all panes with agent status, MRU ordering, terminal preview, and move/kill/swap actions
- **Claude history manager** — Search saved Claude Code sessions, preview transcripts, restore sessions, and trash or delete old history
- **Recoverable trash** — Browse deleted sessions and restore them to their original location
- **Agent event adapter** — Track lifecycle events from Claude Code, other agents, or custom scripts
- **Health checks** — Diagnose dependencies and tmux integration with one command
- **Unified popup UI** — Pane and session popups use the same fzf layout, default terminal background, bottom preview, visible selection background, and bottom shortcut label
- **Status bar icons** — Appends agent state icons to existing `window-status-format`

## Installation

### Via TPM

Add to `~/.tmux.conf`:

```tmux
set -g @plugin 'mingo99/agent-pane.tmux'
```

Then `Prefix + I` to install.

### Manual

Clone and source in `~/.tmux.conf`:

```tmux
run '~/.config/tmux/plugins/agent-pane.tmux/agent.tmux'
```

## Claude Code Hooks

The status icons for Claude Code require Claude lifecycle hooks. Add this to
`~/.claude/settings.json`, or merge the `hooks` block into your existing file:

```json
{
  "hooks": {
    "UserPromptSubmit": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "~/.config/tmux/plugins/agent-pane.tmux/scripts/claude_task_event.sh start",
            "timeout": 5
          }
        ]
      }
    ],
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "~/.config/tmux/plugins/agent-pane.tmux/scripts/claude_task_event.sh stop",
            "timeout": 5
          }
        ]
      }
    ],
    "Notification": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "~/.config/tmux/plugins/agent-pane.tmux/scripts/claude_task_event.sh notify",
            "timeout": 5
          }
        ]
      }
    ]
  }
}
```

These hooks map Claude events to tmux pane state:

| Claude event | tmux state |
|---|---|
| `UserPromptSubmit` | running |
| `Stop` | done + unread when the pane is inactive |
| `Notification` | waiting for input + unread when the pane is inactive |

Restart any existing Claude Code pane after changing `settings.json`; already
running Claude processes may not reload hook settings.

## Pi coding agent

Load the bundled extension (requires Pi with the `agent_settled` event):

```sh
pi -e ~/.config/tmux/plugins/agent-pane.tmux/extensions/pi.ts
```

For automatic loading, add the absolute path to `extensions` in
`~/.pi/agent/settings.json`, merging it with existing settings:

```json
{
  "extensions": ["/absolute/path/to/agent-pane.tmux/extensions/pi.ts"]
}
```

Keep the extension inside this repository: it resolves the status adapter relative
to its own file. Restart Pi or run `/reload` after changing settings.

| Pi event | tmux state |
|---|---|
| `agent_start` | running |
| `agent_settled` | done, or failed on error/abort; unread when inactive |
| `session_start` / `session_shutdown` | clear stale status |

Retries and queued follow-ups stay running until Pi settles. Finishing a turn
marks it done; this extension does not detect interactive prompts from other
extensions. Pi panes appear as agents in the pane navigator. The saved-session
history manager remains specific to Claude Code.

### Generic agent events

Other agents and scripts can report state through the generic adapter while
running inside tmux:

```sh
~/.config/tmux/plugins/agent-pane.tmux/scripts/agent_task_event.sh start "Building project"
~/.config/tmux/plugins/agent-pane.tmux/scripts/agent_task_event.sh done "Build complete"
~/.config/tmux/plugins/agent-pane.tmux/scripts/agent_task_event.sh failed "Tests failed"
~/.config/tmux/plugins/agent-pane.tmux/scripts/agent_task_event.sh input "Approval required"
```

Supported events are `start`, `done`, `failed`, `input`, and `clear`.

## Command Exit Status Integration

The pane watcher can detect that a command ended without shell configuration.
To distinguish successful and failed commands, report the real exit status from
your shell prompt hook.

For zsh, add to `~/.zshrc`:

```zsh
autoload -Uz add-zsh-hook
_agent_pane_report_status() {
  local exit_status=$?
  ~/.config/tmux/plugins/agent-pane.tmux/scripts/report_command_status.sh "$exit_status"
}
add-zsh-hook precmd _agent_pane_report_status
```

For bash, add to `~/.bashrc`:

```bash
_agent_pane_report_status() {
  local exit_status=$?
  ~/.config/tmux/plugins/agent-pane.tmux/scripts/report_command_status.sh "$exit_status"
}
PROMPT_COMMAND="_agent_pane_report_status${PROMPT_COMMAND:+;$PROMPT_COMMAND}"
```

## Keybindings

| Key | Action |
|---|---|
| `prefix + b` | Toggle unread marker on current window |
| `prefix + w` | Toggle pane watch (monitor command completion) |
| `prefix + m` | Jump to latest notified pane (question > unread) |
| `prefix + M` | Jump back to last origin pane |
| `prefix + f` | Open fzf pane navigator popup |
| `prefix + C` | Open Claude Code history manager popup |

### fzf navigator actions

`prefix + f` opens a searchable list of live tmux panes. The list is aligned into fixed columns and the preview is the raw terminal capture from the selected pane.

| Shortcut | Action |
|---|---|
| `Enter` | Jump to the selected pane's existing session and window |
| `Ctrl-x` | Kill selected pane |
| `Ctrl-v` | Move pane to the right of the origin pane |
| `Ctrl-s` | Move pane below the origin pane |
| `Ctrl-t` | Swap with last pane |
| `Ctrl-r` | Reload pane list |
| `Alt-p` | Toggle preview |

Multi-select with `Tab` — selecting multiple panes breaks them into a new window with auto-layout (wide → horizontal, tall → vertical, 3+ → tiled).

### Claude history actions

`prefix + C` scans `~/.claude/projects` and opens a searchable Claude Code history list. It displays Claude's generated or custom session name (with slug/first-prompt fallbacks), and restored windows use the same name. `subagents/` transcripts are skipped by default. Active sessions are previewed with the same raw tmux capture used by the pane navigator; closed sessions use a compact transcript preview with `User` and `Claude` role labels.

| Shortcut | Action |
|---|---|
| `Enter` | Restore selected session in a new tmux window |
| `Ctrl-v` | Restore in a right split |
| `Ctrl-s` | Restore in a bottom split |
| `Ctrl-o` | Type the restore command into the origin pane |
| `Ctrl-i` | Toggle selection for the current session |
| `Ctrl-x` | Delete selected sessions, or the current session if none are selected |
| `Ctrl-y` | Copy session id |
| `Ctrl-z` | Open trash manager |
| `Ctrl-r` | Reload session list |
| `Alt-p` | Toggle preview |

Trash location:

```text
~/.local/share/tmux-claude-sessions/trash/
```

After pressing `Ctrl-x`, choose `t` to move transcripts to trash or `d` to delete them permanently. Both choices require confirmation, support multiple selected sessions, and reopen the session list automatically afterward. Active sessions are protected from both actions.

Press `Ctrl-z` to browse the trash. `Enter` restores a session to its original
path; `Ctrl-x` permanently removes a trash entry. Restoration refuses to
overwrite an existing transcript.

Sessions launched through this manager set pane option `@claude_session_id`, so the history list can mark them as `active` while the pane exists.

## Status Bar Icons

The plugin appends status icons to your existing `window-status-format`:

| Icon | Meaning |
|---|---|
| `󰋗` (blue) | Agent waiting for input |
| `󰅖` (red) | Command/watch failed |
| `󰄬` (green) | Unread output available |
| `󰔟` (yellow) | Task running |

Icons only show on inactive windows. Active window shows the theme format as-is.

## Configuration

Set options before loading the plugin:

```tmux
set -g @agent-pane-key-toggle-unread 'b'
set -g @agent-pane-key-watch 'w'
set -g @agent-pane-key-latest 'm'
set -g @agent-pane-key-back 'M'
set -g @agent-pane-key-panes 'f'
set -g @agent-pane-key-sessions 'C'
set -g @agent-pane-popup-width '92%'
set -g @agent-pane-popup-height '88%'
```

The defaults shown above preserve the plugin's current key layout; change any
key that conflicts with your tmux configuration. The plugin no longer removes
unrelated user bindings or replaces existing global tmux hooks.

The Claude session index is cached under
`${XDG_CACHE_HOME:-~/.cache}/agent-pane`. Set `AGENT_PANE_CACHE_DIR` to use a
different directory.

## Health Check

Run:

```sh
~/.config/tmux/plugins/agent-pane.tmux/scripts/doctor.sh
```

It checks dependencies, executable files, Claude history, and indexed tmux
hooks without changing configuration.

## Development

Run the complete unit and isolated tmux integration suite with:

```sh
bash tests/run.sh
```

The test suite also requires Node.js 24+ for Pi extension tests.

CI runs the same suite on Linux and macOS.

## Scripts

| File | Purpose |
|---|---|
| `agent.tmux` | TPM entry point — sets hooks, keybindings, status |
| `extensions/pi.ts` | Bridges Pi lifecycle events into tmux pane status |
| `scripts/claude_task_event.sh` | Bridges Claude Code hooks into tmux pane status |
| `scripts/agent_task_event.sh` | Generic lifecycle adapter for agents and scripts |
| `scripts/report_command_status.sh` | Reports a watched command's real shell exit status |
| `scripts/doctor.sh` | Checks dependencies and tmux integration |
| `scripts/clear_agent_pane_state.sh` | Clears unread/watch flags on focus |
| `scripts/watch_pane.sh` | Monitors a pane for command completion |
| `scripts/focus_latest_notified.sh` | Jumps to the pane with highest-priority notification |
| `scripts/focus_last_origin.sh` | Jumps back to the previous pane |
| `scripts/window_task_icon.sh` | Renders the agent status icon for a window |
| `scripts/append_agent_status_icon.sh` | Patches window-status-format with the icon |
| `fzf_panes.tmux` | fzf-based pane navigator with status, MRU, preview |
| `claude_sessions.tmux` | fzf-based Claude Code history manager |

## Dependencies

- `bash`, `awk`, `sed`, `date` (standard POSIX)
- `fzf` — required for the pane navigator popup (`f` key)
- `python3` — required for the Claude history manager popup (`C` key)
- `claude` — required to restore Claude Code sessions
- Nerd Font — required for status icons
- tmux ≥ 3.2 (for `display-popup` support)
