#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

bash -n agent.tmux fzf_panes.tmux scripts/*.sh tests/*.sh
python3 -m unittest -v tests/test_claude_sessions.py tests/test_agent_sessions.py tests/test_agent_workspace.py
node tests/test_pi.mjs
bash tests/test_fzf_panes.sh
bash tests/test_tmux_integration.sh
git diff --check
