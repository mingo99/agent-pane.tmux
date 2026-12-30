#!/usr/bin/env bash
# Bridge Claude Code lifecycle hooks to the generic agent event adapter.
set -euo pipefail

event="${1:-}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Claude sends the session id in hook JSON. Persisting it on the pane lets the
# history manager protect sessions started outside its own restore UI.
if [[ ! -t 0 ]] && command -v python3 >/dev/null 2>&1; then
  payload="$(cat)"
  session_id="$(python3 -c '
import json
import sys
try:
    value = json.load(sys.stdin)
    print(value.get("session_id") or value.get("sessionId") or "")
except (json.JSONDecodeError, AttributeError):
    pass
' <<<"$payload")"
  if [[ -n "$session_id" && -n "${TMUX_PANE:-}" ]]; then
    tmux set-option -p -t "$TMUX_PANE" @claude_session_id "$session_id" 2>/dev/null || true
    tmux set-option -p -t "$TMUX_PANE" @agent_kind Claude 2>/dev/null || true
    tmux set-option -p -t "$TMUX_PANE" @agent_session_id "$session_id" 2>/dev/null || true
  fi
fi

case "$event" in
  session_end)
    "$SCRIPT_DIR/agent_task_event.sh" forget
    exec "$SCRIPT_DIR/agent_task_event.sh" clear
    ;;
  start)
    exec "$SCRIPT_DIR/agent_task_event.sh" start "Claude turn"
    ;;
  stop)
    exec "$SCRIPT_DIR/agent_task_event.sh" done
    ;;
  notify)
    exec "$SCRIPT_DIR/agent_task_event.sh" input "Claude notification / input"
    ;;
  *)
    exit 0
    ;;
esac
