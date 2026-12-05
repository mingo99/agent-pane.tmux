#!/usr/bin/env bash
# Diagnose dependencies, installation state, and tmux integration.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
failures=0
warnings=0

pass() { printf 'PASS  %s\n' "$*"; }
warn() { printf 'WARN  %s\n' "$*"; warnings=$((warnings + 1)); }
fail() { printf 'FAIL  %s\n' "$*"; failures=$((failures + 1)); }

for command in bash tmux python3 fzf; do
  if command -v "$command" >/dev/null 2>&1; then
    case "$command" in
      tmux) version="$(tmux -V 2>&1 | head -n 1 || true)" ;;
      python3) version="$(python3 --version 2>&1 | head -n 1 || true)" ;;
      *) version="$($command --version 2>&1 | head -n 1 || true)" ;;
    esac
    pass "$command: ${version:-installed}"
  elif [[ "$command" == bash || "$command" == tmux ]]; then
    fail "$command is required"
  else
    warn "$command is missing; related features are unavailable"
  fi
done

for file in agent.tmux fzf_panes.tmux claude_sessions.tmux scripts/agent_task_event.sh scripts/report_command_status.sh; do
  if [[ -x "$ROOT/$file" ]]; then
    pass "$file is executable"
  else
    fail "$file is missing or not executable"
  fi
done

agent_clis=()
for command in claude pi codex opencode zcode kimi; do
  if command -v "$command" >/dev/null 2>&1; then
    agent_clis+=("$command")
  fi
done
if (( ${#agent_clis[@]} )); then
  pass "Agent CLIs: ${agent_clis[*]}"
else
  warn "No supported agent CLI is on PATH"
fi

if tmux list-sessions >/dev/null 2>&1; then
  hooks="$(tmux show-hooks -g 2>/dev/null || true)"
  for hook in 'client-attached\[910\]' 'after-select-pane\[910\]' 'after-select-window\[910\]' 'client-session-changed\[910\]'; do
    if grep -Eq "^$hook " <<<"$hooks"; then
      pass "tmux hook installed: ${hook//\\/}"
    else
      warn "tmux hook not loaded: ${hook//\\/}"
    fi
  done
else
  warn "no tmux server is running; hook checks skipped"
fi

printf '\nSummary: %d failure(s), %d warning(s)\n' "$failures" "$warnings"
(( failures == 0 ))
