#!/usr/bin/env bash
# Exact identity is scoped to the lifetime of an explicit resume, never guessed.
set -u
kind="$1" sid="$2"; shift 2
if [[ -n "${TMUX_PANE:-}" ]]; then
  tmux set-option -p -t "$TMUX_PANE" @agent_resume_pid "$$" || true
  tmux set-option -p -t "$TMUX_PANE" @agent_kind "$kind" || true
  tmux set-option -p -t "$TMUX_PANE" @agent_session_id "$sid" || true
  if [[ "$kind" == Claude ]]; then
    tmux set-option -p -t "$TMUX_PANE" @claude_session_id "$sid" || true
  fi
  trap 'tmux set-option -p -u -t "$TMUX_PANE" @agent_resume_pid 2>/dev/null || true; tmux set-option -p -u -t "$TMUX_PANE" @agent_kind 2>/dev/null || true; tmux set-option -p -u -t "$TMUX_PANE" @agent_session_id 2>/dev/null || true; tmux set-option -p -u -t "$TMUX_PANE" @claude_session_id 2>/dev/null || true' EXIT
fi
"$@"
