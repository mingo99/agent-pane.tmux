#!/usr/bin/env bash
# ============================================================
# tmux-agent-pane — Agent task tracker, notification, and
#                   fzf pane navigator for tmux.
#
# Install via TPM:
#   set -g @plugin 'mingo99/agent-pane.tmux'
#
# Or source directly:
#   run '~/.config/tmux/plugins/agent-pane.tmux/agent.tmux'
# ============================================================
set -euo pipefail

CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="$CURRENT_DIR/scripts"

# ============================================================
# Hooks — clear unread/watch state on focus events
# ============================================================

tmux set-hook -g 'client-attached[910]' \
  "run -b \"bash '$SCRIPTS/clear_agent_pane_state.sh' #{q:pane_id} #{q:window_id}\""

tmux set-hook -g 'after-select-pane[910]' \
  "run -b \"bash '$SCRIPTS/clear_agent_pane_state.sh' #{q:pane_id} #{q:window_id}\""
tmux set-hook -g 'after-select-pane[911]' \
  "run -b \"bash '$CURRENT_DIR/fzf_panes.tmux' update_mru_pane_ids\""

tmux set-hook -g 'after-select-window[910]' \
  "run -b \"bash '$SCRIPTS/clear_agent_pane_state.sh' #{q:pane_id} #{q:window_id}\""
tmux set-hook -g 'after-select-window[911]' \
  "run -b \"bash '$CURRENT_DIR/fzf_panes.tmux' update_mru_pane_ids\""

tmux set-hook -g 'client-session-changed[910]' \
  "run -b \"bash '$SCRIPTS/clear_agent_pane_state.sh' #{q:pane_id} #{q:window_id}\""

# ============================================================
# Keybindings
# ============================================================

option_or_default() {
  local option="$1" fallback="$2" value
  value="$(tmux show-option -gqv "$option")"
  printf '%s' "${value:-$fallback}"
}

KEY_TOGGLE_UNREAD="$(option_or_default @agent-pane-key-toggle-unread b)"
KEY_WATCH="$(option_or_default @agent-pane-key-watch w)"
KEY_LATEST="$(option_or_default @agent-pane-key-latest m)"
KEY_BACK="$(option_or_default @agent-pane-key-back M)"
KEY_PANES="$(option_or_default @agent-pane-key-panes f)"
KEY_SESSIONS="$(option_or_default @agent-pane-key-sessions C)"
POPUP_WIDTH="$(option_or_default @agent-pane-popup-width 92%)"
POPUP_HEIGHT="$(option_or_default @agent-pane-popup-height 88%)"

# Toggle unread marker on current window
tmux bind "$KEY_TOGGLE_UNREAD" run-shell \
  'val=$(tmux show -wv @unread 2>/dev/null); if [ "$val" = "1" ]; then tmux set -wu @unread; tmux set -wu @watch_failed; else tmux set -w @unread 1; tmux set -wu @watch_failed; fi; tmux refresh-client -S'

# Toggle pane watch (monitor command completion)
tmux bind "$KEY_WATCH" run-shell -b \
  "val=\$(tmux show-options -pqv -t \"#{pane_id}\" @pane_watching); if [ \"\$val\" = \"1\" ]; then tmux set-option -p -u -t \"#{pane_id}\" @pane_watching; tmux refresh-client -S; else bash '$SCRIPTS/watch_pane.sh' \"#{pane_id}\" \"#{window_id}\"; fi"

# Jump to latest notified pane
tmux bind "$KEY_LATEST" run-shell \
  "test -f '$SCRIPTS/focus_latest_notified.sh' && bash '$SCRIPTS/focus_latest_notified.sh' || true"

# Jump back to last origin pane
tmux bind "$KEY_BACK" run-shell \
  "test -f '$SCRIPTS/focus_last_origin.sh' && bash '$SCRIPTS/focus_last_origin.sh' || true"

# fzf pane navigator in a popup
tmux bind "$KEY_PANES" display-popup -E -w "$POPUP_WIDTH" -h "$POPUP_HEIGHT" -T ' pane navigator ' \
  -b rounded -s 'bg=default,fg=default' -S 'bg=default,fg=default' \
  "bash '$CURRENT_DIR/fzf_panes.tmux' do_action"

# Unified agent session picker. Leave tmux's lowercase c binding alone.
tmux bind "$KEY_SESSIONS" display-popup -E -d '#{pane_current_path}' -w "$POPUP_WIDTH" -h "$POPUP_HEIGHT" -T ' Agent sessions ' \
  -b rounded -s 'bg=default,fg=default' -S 'bg=default,fg=default' \
  "TMUX_ORIGIN_PANE='#{pane_id}' '$CURRENT_DIR/claude_sessions.tmux' --agents"

# New optional bindings: never replace an existing unrelated binding.
KEY_INBOX="$(option_or_default @agent-pane-key-inbox A)"
KEY_LAUNCHER="$(option_or_default @agent-pane-key-launcher G)"
bind_workspace_popup() {
  local key="$1" flag="$2" title="$3" existing
  [[ "$key" == none ]] && return 0
  existing="$(tmux list-keys -T prefix "$key" 2>/dev/null || true)"
  if [[ -z "$existing" || "$existing" == *agent_workspace.py* ]]; then
    tmux bind "$key" display-popup -E -d '#{pane_current_path}' -w "$POPUP_WIDTH" -h "$POPUP_HEIGHT" -T "$title" \
      "TMUX_ORIGIN_PANE='#{pane_id}' python3 '$CURRENT_DIR/agent_workspace.py' $flag"
  fi
}
bind_workspace_popup "$KEY_INBOX" --inbox ' Agent Inbox '
bind_workspace_popup "$KEY_LAUNCHER" --launch ' Agent Launcher '

# ============================================================
# Status bar — append agent task icon to window format
# ============================================================

# Run after TPM/theme plugins have loaded so the tokyonight
# window-status-format is already set and we can patch it.
bash "$SCRIPTS/append_agent_status_icon.sh"
