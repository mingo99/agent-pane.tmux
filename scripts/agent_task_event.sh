#!/usr/bin/env bash
# Generic lifecycle adapter for agent CLIs and user scripts.
set -euo pipefail

event="${1:-}"
summary="${2:-}"
pane_id="${TMUX_PANE:-}"
[[ -n "$pane_id" ]] || exit 0
tmux has-session 2>/dev/null || exit 0

active_pane="$(tmux display-message -p '#{pane_id}' 2>/dev/null || true)"
now="$(date +%s)"

set_pane() {
  tmux set-option -p -t "$pane_id" "$@" 2>/dev/null || true
}

unset_pane() {
  tmux set-option -p -u -t "$pane_id" "$1" 2>/dev/null || true
}

mark_unread_if_inactive() {
  if [[ "$pane_id" != "$active_pane" ]]; then
    set_pane @agent_unread 1
  else
    unset_pane @agent_unread
  fi
}

case "$event" in
  identify)
    [[ -n "$summary" && -n "${3:-}" ]] || exit 0
    set_pane @agent_kind "$summary"
    set_pane @agent_session_id "$3"
    exit 0
    ;;
  forget)
    unset_pane @agent_kind
    unset_pane @agent_session_id
    unset_pane @claude_session_id
    exit 0
    ;;
  start|running)
    set_pane @agent_status running
    set_pane @agent_started_at "$now"
    unset_pane @agent_summary
    unset_pane @agent_unread
    unset_pane @op_question_pending
    ;;
  stop|done)
    set_pane @agent_status done
    unset_pane @op_question_pending
    mark_unread_if_inactive
    ;;
  fail|failed)
    set_pane @agent_status failed
    unset_pane @op_question_pending
    mark_unread_if_inactive
    ;;
  notify|input)
    set_pane @agent_status input
    set_pane @op_question_pending 1
    mark_unread_if_inactive
    ;;
  clear)
    unset_pane @agent_status
    unset_pane @agent_summary
    unset_pane @agent_updated_at
    unset_pane @agent_started_at
    unset_pane @agent_unread
    unset_pane @op_question_pending
    tmux refresh-client -S 2>/dev/null || true
    exit 0
    ;;
  *)
    exit 0
    ;;
esac

set_pane @agent_updated_at "$now"
if [[ -n "$summary" ]]; then
  set_pane @agent_summary "$summary"
fi
tmux refresh-client -S 2>/dev/null || true
