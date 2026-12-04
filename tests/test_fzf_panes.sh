#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT
export CALL_LOG="$TEST_DIR/calls"

# A PATH stub works even when the parent and child use different Bash versions.
cat > "$TEST_DIR/tmux" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$CALL_LOG"
if [[ $1 == display-message ]]; then
    printf '$7\t@8\t%%9\n'
fi
STUB
chmod +x "$TEST_DIR/tmux"

PATH="$TEST_DIR:$PATH" bash "$ROOT/fzf_panes.tmux" focus_pane %9

call_count=$(wc -l <"$CALL_LOG" | tr -d ' ')
first_call=$(sed -n '1p' "$CALL_LOG")
second_call=$(sed -n '2p' "$CALL_LOG")
[[ $call_count -eq 2 ]]
[[ $first_call == $'display-message -p -t %9 #{session_id}\t#{window_id}\t#{pane_id}' ]]
[[ $second_call == 'switch-client -t $7 ; select-window -t @8 ; select-pane -t %9' ]]

printf 'ok - selected pane switches session, window, and pane\n'
