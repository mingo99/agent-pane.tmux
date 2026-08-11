#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
CALL_LOG=$(mktemp)
trap 'rm -f "$CALL_LOG"' EXIT
export CALL_LOG

tmux() {
    printf '%s\n' "$*" >>"$CALL_LOG"
    if [[ $1 == display-message ]]; then
        printf '$7\t@8\t%%9\n'
    fi
}
export -f tmux

bash "$ROOT/fzf_panes.tmux" focus_pane %9

call_count=$(wc -l <"$CALL_LOG" | tr -d ' ')
first_call=$(sed -n '1p' "$CALL_LOG")
second_call=$(sed -n '2p' "$CALL_LOG")
[[ $call_count -eq 2 ]]
[[ $first_call == $'display-message -p -t %9 #{session_id}\t#{window_id}\t#{pane_id}' ]]
[[ $second_call == 'switch-client -t $7 ; select-window -t @8 ; select-pane -t %9' ]]

printf 'ok - selected pane switches session, window, and pane\n'
