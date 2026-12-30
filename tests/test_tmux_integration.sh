#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SOCKET="agent-pane-test-$$"
cleanup() { tmux -L "$SOCKET" kill-server 2>/dev/null || true; }
trap cleanup EXIT

tmux -L "$SOCKET" -f /dev/null new-session -d -s audit
tmux -L "$SOCKET" split-window -d
socket_path=$(tmux -L "$SOCKET" display-message -p '#{socket_path}')
server_pid=$(tmux -L "$SOCKET" display-message -p '#{pid}')
tmux_env="$socket_path,$server_pid,0"
panes=$(tmux -L "$SOCKET" list-panes -F '#{pane_id}')
pane1=$(printf '%s\n' "$panes" | sed -n '1p')
pane2=$(printf '%s\n' "$panes" | sed -n '2p')

TMUX="$tmux_env" tmux set-hook -g after-select-pane 'display-message user-hook'
TMUX="$tmux_env" tmux bind-key P display-message user-binding
TMUX="$tmux_env" bash "$ROOT/agent.tmux"
TMUX="$tmux_env" bash "$ROOT/agent.tmux"

hooks=$(TMUX="$tmux_env" tmux show-hooks -g after-select-pane)
grep -Fq 'after-select-pane[0] display-message user-hook' <<<"$hooks"
[[ $(grep -Fc 'after-select-pane[910]' <<<"$hooks") -eq 1 ]]
[[ $(grep -Fc 'after-select-pane[911]' <<<"$hooks") -eq 1 ]]
TMUX="$tmux_env" tmux list-keys -T prefix P | grep -Fq 'user-binding'
TMUX="$tmux_env" tmux list-keys -T prefix c | grep -Fq 'new-window'
TMUX="$tmux_env" tmux list-keys -T prefix C | grep -Fq -- '--agents'
TMUX="$tmux_env" tmux list-keys -T prefix A | grep -Fq -- '--inbox'
TMUX="$tmux_env" tmux list-keys -T prefix G | grep -Fq -- '--launch'

tmux -L "$SOCKET" rename-session 'audit|special'
pane_rows=$(TMUX="$tmux_env" TMUX_PANE="$pane1" bash "$ROOT/fzf_panes.tmux" panes_src)
grep -Fq "${pane2}"$'\t''audit|' <<<"$pane_rows"
grep -Fq 'shell' <<<"$pane_rows"

tmux -L "$SOCKET" select-pane -t "$pane1"
TMUX="$tmux_env" TMUX_PANE="$pane2" "$ROOT/scripts/agent_task_event.sh" done "background task"
[[ $(tmux -L "$SOCKET" show-options -pqv -t "$pane2" @agent_status) == done ]]
[[ $(tmux -L "$SOCKET" show-options -pqv -t "$pane2" @agent_unread) == 1 ]]

TMUX="$tmux_env" TMUX_PANE="$pane1" "$ROOT/scripts/agent_task_event.sh" done
[[ -z $(tmux -L "$SOCKET" show-options -pqv -t "$pane1" @agent_unread) ]]

printf '{"session_id":"claude-session-id"}\n' | \
  TMUX="$tmux_env" TMUX_PANE="$pane2" "$ROOT/scripts/claude_task_event.sh" start
[[ $(tmux -L "$SOCKET" show-options -pqv -t "$pane2" @claude_session_id) == claude-session-id ]]

TMUX="$tmux_env" TMUX_PANE="$pane2" "$ROOT/scripts/agent_task_event.sh" input "Approval pending"
TMUX="$tmux_env" bash "$ROOT/scripts/clear_agent_pane_state.sh" "$pane2" "$(tmux -L "$SOCKET" display-message -p -t "$pane2" '#{window_id}')"
[[ $(tmux -L "$SOCKET" show-options -pqv -t "$pane2" @op_question_pending) == 1 ]]
[[ $(tmux -L "$SOCKET" show-options -pqv -t "$pane2" @agent_status) == input ]]
[[ -z $(tmux -L "$SOCKET" show-options -pqv -t "$pane2" @agent_unread) ]]
TMUX="$tmux_env" python3 "$ROOT/agent_workspace.py" --json | python3 -c 'import json,sys; assert any(r["pending"] for r in json.load(sys.stdin))'
TMUX="$tmux_env" TMUX_PANE="$pane2" "$ROOT/scripts/agent_task_event.sh" clear

# Resumed Claude must retain its legacy active ID even without configured hooks.
TMUX="$tmux_env" TMUX_PANE="$pane2" "$ROOT/scripts/resume_agent.sh" Claude fixture-id bash -c '
  [[ $(tmux show-options -pqv -t "$TMUX_PANE" @claude_session_id) == fixture-id ]] &&
  [[ $(tmux show-options -pqv -t "$TMUX_PANE" @agent_session_id) == fixture-id ]]
'
[[ -z $(tmux -L "$SOCKET" show-options -pqv -t "$pane2" @claude_session_id) ]]
[[ -z $(tmux -L "$SOCKET" show-options -pqv -t "$pane2" @agent_session_id) ]]

tmux -L "$SOCKET" set-option -p -t "$pane2" @pane_watching 1
TMUX="$tmux_env" TMUX_PANE="$pane2" "$ROOT/scripts/report_command_status.sh" 7
[[ $(tmux -L "$SOCKET" show-options -pqv -t "$pane2" @pane_watch_done) == 1 ]]
[[ $(tmux -L "$SOCKET" show-options -pqv -t "$pane2" @pane_watch_exit_status) == 7 ]]
tmux -L "$SOCKET" set-option -p -u -t "$pane2" @pane_watching
tmux -L "$SOCKET" set-option -p -u -t "$pane2" @pane_watch_done
tmux -L "$SOCKET" set-option -p -u -t "$pane2" @pane_watch_exit_status

tmux -L "$SOCKET" send-keys -t "$pane2" 'sleep 30' C-m
for _ in 1 2 3 4 5 6 7 8 9 10; do
  [[ $(tmux -L "$SOCKET" display-message -p -t "$pane2" '#{pane_current_command}') == sleep ]] && break
  sleep 0.1
done
window_id=$(tmux -L "$SOCKET" display-message -p -t "$pane2" '#{window_id}')
TMUX="$tmux_env" TMUX_PANE="$pane2" "$ROOT/scripts/watch_pane.sh" "$pane2" "$window_id" &
watcher_pid=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
  watching=$(tmux -L "$SOCKET" show-options -pqv -t "$pane2" @pane_watching)
  summary=$(tmux -L "$SOCKET" show-options -pqv -t "$pane2" @agent_summary)
  [[ "$watching" == 1 && "$summary" == sleep ]] && break
  sleep 0.1
done
tmux -L "$SOCKET" set-option -p -u -t "$pane2" @pane_watching
wait "$watcher_pid"
[[ -z $(tmux -L "$SOCKET" show-options -pqv -t "$pane2" @agent_status) ]]
tmux -L "$SOCKET" send-keys -t "$pane2" C-c

TMUX="$tmux_env" "$ROOT/scripts/doctor.sh" | grep -Fq 'Summary: 0 failure(s)'

printf 'ok - hooks, bindings, lifecycle events, and exit status integration\n'
