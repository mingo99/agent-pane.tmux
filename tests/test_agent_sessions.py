import json
import os
import pathlib
import shlex
import sqlite3
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "claude_sessions.tmux"


class AgentSessionsTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = pathlib.Path(temp.name)
        self.cwd = self.home / "project space 'quote'"
        self.cwd.mkdir()
        self.bin = self.home / "bin"
        self.bin.mkdir()
        self.env = {
            **os.environ,
            "CLAUDE_CONFIG_DIR": str(self.home / "claude"),
            "AGENT_PANE_CACHE_DIR": str(self.home / "cache"),
            "AGENT_PANE_DATA_DIR": str(self.home / "plugin-data"),
            "PI_CODING_AGENT_SESSION_DIR": str(self.home / "pi"),
            "CODEX_HOME": str(self.home / "codex"),
            "KIMI_CODE_HOME": str(self.home / "kimi"),
            "ZCODE_SESSION_DB_PATH": str(self.home / "zcode.db"),
            "OPENCODE_DB": str(self.home / "opencode.db"),
            "TMUX_ORIGIN_PANE": "%42",
            "PATH": f"{self.bin}:{os.environ['PATH']}",
            "CALL_LOG": str(self.home / "commands"),
        }
        self.write_jsonl("claude/projects/proj/claude.jsonl", [
            [],
            {"sessionId": "claude-id", "customTitle": "Claude project", "cwd": str(self.cwd), "timestamp": 12,
             "message": {"role": "user", "content": "Claude prompt"}},
        ])
        self.pi_path = self.write_jsonl("pi/subfolder/Pi's session.jsonl", [
            {"type": "session", "id": "pi-id", "cwd": str(self.cwd)},
            {"type": "message", "message": {"role": "user", "content": [{"type": "text", "text": "Pi prompt"}]}},
            {"type": "session_info", "name": "Pi project"},
        ])
        self.write_jsonl("codex/sessions/2026/rollout-codex.jsonl", [
            {"type": "session_meta", "payload": {"id": "codex-id", "cwd": str(self.cwd)}},
            {"type": "response_item", "payload": {
                "type": "message", "role": "user", "content": [{"type": "input_text", "text": "Codex project"}],
            }},
        ])
        self.write_jsonl("kimi/sessions/project/kimi-id/session-meta/state.json", [
            {"title": "Kimi project", "lastPrompt": "Kimi prompt", "cwd": str(self.cwd)},
        ])
        self.write_zcode_db()
        self.write_stub("opencode", """if [ "$1" = session ]; then
    printf '%s\n' "$OPENCODE_SESSIONS"
else
    printf '%s\n' '{"messages":[{"info":{"role":"assistant"},"parts":[{"type":"text","text":"OpenCode reply"}]}]}'
fi
""")
        self.env["OPENCODE_SESSIONS"] = json.dumps([{
            "id": "ses_123", "title": "OpenCode project", "directory": str(self.cwd), "updated": 1780000000000,
        }])
        for cli in ("pi", "codex", "claude", "zcode", "kimi"):
            self.write_stub(cli, "exit 0\n")
        self.write_stub("tmux", """if [ "$1" = display-message ]; then
    printf '%s\n' '$7'
else
    printf '%s\n' "$@" > "$CALL_LOG"
fi
""")

    def write_jsonl(self, relative, records):
        path = self.home / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("".join(json.dumps(record) + "\n" for record in records), encoding="utf-8")
        return path

    def write_stub(self, name, script):
        file = self.bin / name
        file.write_text("#!/bin/sh\n" + script, encoding="utf-8")
        file.chmod(0o755)

    def write_zcode_db(self):
        with sqlite3.connect(self.env["ZCODE_SESSION_DB_PATH"]) as db:
            db.executescript("""
                CREATE TABLE session (id, directory, title, time_updated, parent_id, time_deleted);
                CREATE TABLE message (id, data, session_id, time_created);
                CREATE TABLE part (message_id, data, time_created);
            """)
            db.executemany("INSERT INTO session VALUES (?, ?, ?, 1780000000000, ?, ?)", [
                ("session_z", str(self.cwd), "ZCode project", None, None),
                ("child", str(self.cwd), "Hidden child", "session_z", None),
                ("deleted", str(self.cwd), "Hidden deleted", None, 1780000000000),
            ])
            db.execute("INSERT INTO message VALUES ('m', '{\"role\":\"assistant\"}', 'session_z', 1)")
            db.execute("INSERT INTO part VALUES ('m', '{\"type\":\"text\",\"text\":\"ZCode reply\"}', 1)")

    def run_picker(self, *args):
        return subprocess.check_output([sys.executable, str(SCRIPT), *args], cwd=self.home, env=self.env, text=True)

    def test_combined_list_preserves_legacy_claude_view(self):
        output = self.run_picker("--list-agents")
        rows = [line.split("\t", 1) for line in output.splitlines()]
        keys = {json.loads(key)[0]: key for key, _ in rows}
        self.assertEqual(set(keys), {"Claude", "Pi", "Codex", "OpenCode", "ZCode", "Kimi Code"})
        self.assertNotIn("Hidden", output)
        self.assertIn("Claude project", self.run_picker("--list"))
        self.assertNotIn("Pi project", self.run_picker("--list"))

        for agent, snippet in {
            "Claude": "Claude prompt", "Pi": "Pi prompt", "Codex": "Codex project", "OpenCode": "OpenCode reply",
            "ZCode": "ZCode reply", "Kimi Code": "Kimi prompt",
        }.items():
            self.assertIn(snippet, self.run_picker("--preview-agent", keys[agent]))

    def test_selected_session_uses_agent_resume_command_and_origin(self):
        # Pi resolves resume paths from the restored project, not the picker cwd.
        self.env["PI_CODING_AGENT_SESSION_DIR"] = "pi"
        for agent, expected in {
            "Pi": ["pi", "--session", str(self.pi_path)],
            "Codex": ["codex", "resume", "codex-id"],
            "OpenCode": ["opencode", "--session", "ses_123"],
            "ZCode": ["zcode", "--resume", "session_z"],
            "Kimi Code": ["kimi", "--session", "kimi-id"],
        }.items():
            with self.subTest(agent=agent):
                key = next(
                    line for line in self.run_picker("--list-agents").splitlines()
                    if json.loads(line.split("\t", 1)[0])[0] == agent
                )
                self.env["SELECTED"] = key
                self.write_stub("fzf", """printf '\n%s\n' "$SELECTED" """)
                self.run_picker("--agents")
                args = (self.home / "commands").read_text().splitlines()
                self.assertEqual(args[:5], ["new-window", "-t", "$7:", "-c", str(self.cwd)])
                resume = shlex.split(args[-1])
                if agent == "Pi":
                    # macOS reports a physical cwd (e.g. /private/var), while
                    # the fixture path can use an equivalent symlink (/var).
                    self.assertEqual(resume[:-1], [str(ROOT / "scripts" / "resume_agent.sh"), agent, "pi-id", *expected[:-1]])
                    path = pathlib.Path(resume[-1])
                    self.assertTrue(path.is_absolute())
                    self.assertTrue(path.samefile(self.pi_path))
                else:
                    self.assertEqual(resume, [str(ROOT / "scripts" / "resume_agent.sh"), agent, expected[-1], *expected])

    def test_shared_trash_hides_and_restores_all_providers(self):
        original = self.run_picker("--list-agents")
        snapshot = {
            path: path.read_bytes()
            for path in (
                self.pi_path, self.home / "zcode.db", self.home / "claude/projects/proj/claude.jsonl",
                self.home / "codex/sessions/2026/rollout-codex.jsonl",
                self.home / "kimi/sessions/project/kimi-id/session-meta/state.json",
            )
        }
        self.env["SELECTED"] = original
        self.env["PICKER_CALLS"] = str(self.home / "picker-calls")
        self.write_stub("fzf", """if [ -f "$PICKER_CALLS" ]; then exit 130; fi
printf '%s' done > "$PICKER_CALLS"
printf 'ctrl-x\n%s' "$SELECTED"
""")
        self.run_picker("--agents")
        self.assertEqual(self.run_picker("--list-agents"), "")
        trash_list = self.run_picker("--list-agent-trash")
        selected_agents = lambda rows: {
            json.loads(row.split("\t", 1)[0])[0] for row in rows.splitlines()
        }
        self.assertEqual(selected_agents(trash_list), selected_agents(original))
        self.assertEqual(len(trash_list.splitlines()), 6)

        # Toggle to the trash from an empty session list, then restore the
        # selected entries in a single batch.
        (self.home / "picker-calls").unlink()
        self.env["SELECTED"] = trash_list
        self.write_stub("fzf", """case "$(cat "$PICKER_CALLS" 2>/dev/null)" in
    '') printf '%s' trash > "$PICKER_CALLS"; printf 'ctrl-z\n'; exit 1 ;;
    trash)
        case "$FZF_DEFAULT_COMMAND" in *--list-agent-trash) ;; *) exit 99 ;; esac
        printf '%s' done > "$PICKER_CALLS"
        printf 'enter\n%s' "$SELECTED"
        ;;
    *) exit 130 ;;
esac
""")
        self.run_picker("--agents")
        self.assertEqual(self.run_picker("--list-agent-trash"), "")
        self.assertEqual(self.run_picker("--list-agents"), original)
        for path, contents in snapshot.items():
            self.assertEqual(path.read_bytes(), contents, path)


if __name__ == "__main__":
    unittest.main()
