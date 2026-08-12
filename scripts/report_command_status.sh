#!/usr/bin/env bash
# Report the last shell command exit status to an active pane watcher.
set -euo pipefail

exit_status="${1:-}"
pane_id="${TMUX_PANE:-}"

[[ "$exit_status" =~ ^[0-9]+$ ]] || exit 0
[[ -n "$pane_id" ]] || exit 0
[[ "$(tmux show-options -pqv -t "$pane_id" @pane_watching 2>/dev/null || true)" == "1" ]] || exit 0

tmux set-option -p -t "$pane_id" @pane_watch_exit_status "$exit_status" 2>/dev/null || true
tmux set-option -p -t "$pane_id" @pane_watch_done 1 2>/dev/null || true
