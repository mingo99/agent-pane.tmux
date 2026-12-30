# agent-pane.tmux

> Agent task tracker, notification system, and fzf pane navigator for tmux.

Tracks AI agent task lifecycle (running -> done/failed), provides unread/watch markers per pane/window, and bundles matching fzf popups for live panes and saved agent sessions.

## Features

- **Task tracking** — Watch pane commands and track running/done/failed state
- **Unread markers** — Per-pane and per-window "has new output" flags
- **Input pending** — Detects when an agent is waiting for user input
- **Focus-aware clearing** — Unread markers auto-clear when pane/window is selected
- **fzf pane navigator** — Browse all panes with agent status, MRU ordering, terminal preview, and move/kill/swap actions
- **Agent sessions** — Search and resume saved Claude Code, Pi, Codex, OpenCode, ZCode, and Kimi Code conversations
- **Shared session trash** — Hide saved sessions from the picker and restore them across all supported agents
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
extensions. Pi panes appear as agents in the pane navigator. Saved Pi conversations are also available in the unified session picker.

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
| `prefix + c` | Create a new tmux window (tmux default) |
| `prefix + C` | Search and resume saved agent sessions |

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

### Agent sessions

`prefix + C` opens a combined list ordered by most recently updated. Search
by agent, title, working directory, or session ID. Enter resumes in a new
window, Ctrl-v splits right, Ctrl-s splits below, and Ctrl-o resumes in the
origin pane. Use Ctrl-r to reload and Alt-p to toggle the preview.

| Agent | Session source | Resume command |
|---|---|---|
| Claude Code | `~/.claude/projects` or `CLAUDE_CONFIG_DIR` | `claude --resume ID` |
| Pi | `~/.pi/agent/sessions`, `PI_CODING_AGENT_SESSION_DIR`, or Pi's `sessionDir` setting | `pi --session PATH` |
| Codex | `~/.codex/sessions` or `CODEX_HOME` | `codex resume ID` |
| OpenCode | Local session database and `opencode session list` for the origin project | `opencode --session ID` |
| ZCode | `~/.zcode/cli/db/db.sqlite` or `ZCODE_SESSION_DB_PATH` | `zcode --resume ID` |
| Kimi Code | `~/.kimi-code/sessions` or `KIMI_CODE_HOME` | `kimi --session ID` |

Install the agent's CLI to resume a session. Kimi Code shows the last saved
prompt in the preview when available.

### Shared session trash

Use Tab to select sessions from any supported agent, then Ctrl-x to move them
to the plugin's trash. Ctrl-z switches between the session list and the trash.
In the trash, select one or more sessions and press Enter to bring them back.
Ctrl-y in the session list copies the current session ID to the tmux paste
buffer.

The trash hides sessions in this plugin only. It leaves the original files
and databases in place, so a trashed session is still visible in the agent's
own history. The trash is stored in
`${XDG_DATA_HOME:-~/.local/share}/agent-pane/session-trash.sqlite3`. Set
`AGENT_PANE_DATA_DIR` to keep the plugin's trash in another directory.

If you previously moved Claude transcripts with the old file-based trash,
run `claude_sessions.tmux` directly and press Ctrl-z to recover those files.
New trash actions in the unified picker use the shared trash described above.

## Agent Inbox and launcher

Two optional popups supplement the existing pane and session navigators.
Defaults are **prefix + A** (Inbox) and **prefix + G** (launcher). Existing
unrelated key bindings are left alone; pick a free key if either is occupied,
or set the option to `none` to disable it.

```tmux
set -g @agent-pane-key-inbox 'A'
set -g @agent-pane-key-launcher 'G'
```

### Agent Inbox

Enter focuses the selected live pane. Ctrl-r refreshes all tasks; Alt-1 shows
pending/unread, Alt-2 running, Alt-3 finished/failed, Alt-0 all. Elapsed time
is measured from the start event; it is unknown if no start was observed.
Viewing a pane only clears unread state, not waiting-for-input or task state.
A new start, completion, failure, or explicit clear resolves the pending
marker. A finished turn is not proof that tests or a command succeeded.
Rows remain available in the all/finished filters while the pane exists.

For local tooling, run:

```sh
python3 ~/.tmux/plugins/agent-pane.tmux/agent_workspace.py --json
```

It returns a snapshot of observed live task metadata (including summaries
provided by the adapter and project basenames). There is no networking,
background daemon, or history database. Treat summaries as potentially
private; redact or omit them before publishing to any external dashboard.
For agents without lifecycle hooks, missing state means unknown.

### Live session association

Enter in the six-agent session picker focuses an exact matching live pane
instead of opening another window. Explicit Ctrl-v, Ctrl-s and Ctrl-o
retain their resume behavior; those can start another instance. If multiple
live panes report the same session, use the pane navigator to choose one.
The picker never matches merely by project path. Explicit resumes through
the picker register the native ID for the lifetime of their wrapper; Claude
hook JSON and Pi's session manager can identify native sessions too. For
other directly launched agents without identity hooks, association is not
known until resumed through the picker; no transcript heuristics are used.

Optionally add a Claude SessionEnd hook calling
`scripts/claude_task_event.sh session_end` to clear native identity when a
manually launched session closes. For custom adapters, report exact native
identity via `agent_task_event.sh identify "Codex" "<native-session-id>"`
and `forget` on exit; don't mistake the working directory for an ID.

### Project launcher

The popup searches the current directory and immediate child directories
of configured project roots, selects an installed Agent/preset, then opens
a window, right pane, or lower pane. The existing directory is the first
checkout option. Creating a new Git worktree requires choosing the explicit
worktree option, an unused absolute path and a new branch name, and a
separate confirmation; no branch or existing worktree is overwritten.

Set `AGENT_PANE_PROJECT_ROOTS` to a colon-separated list of roots (default
`~/Workspace`). Define optional model/start-argument presets in
`~/.config/agent-pane/launcher.json` (or `AGENT_PANE_PRESETS`):

```json
[
  {"name":"Claude default","agent":"Claude","args":[]},
  {"name":"Codex model","agent":"Codex","args":["--model","MODEL_NAME"]},
  {"name":"Pi model","agent":"Pi","args":["--model","MODEL_NAME"]}
]
```

Use model names and flags supported by your installed CLI. Arguments are
passed as individual argv elements, without shell evaluation. No API keys
are needed in this file. The default presets contain no flags.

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

It checks dependencies, executable files, supported agent CLIs, and indexed
tmux hooks without changing configuration.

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
| `claude_sessions.tmux` | fzf session picker and legacy Claude history manager |
| `session_history.py` | Shared trash for all supported agents |

## Dependencies

- `bash`, `awk`, `sed`, `date` (standard POSIX)
- `fzf` — required for the pane navigator popup (`f` key)
- `python3` — required for the agent session picker (`C` key)
- `claude` — required to restore Claude Code sessions
- Nerd Font — required for status icons
- tmux ≥ 3.2 (for `display-popup` support)
