#!/usr/bin/env python3

import importlib.machinery
import importlib.util
import json
import pathlib
import sys
import tempfile
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "claude_sessions.tmux"
loader = importlib.machinery.SourceFileLoader("claude_sessions", str(SCRIPT))
spec = importlib.util.spec_from_loader(loader.name, loader)
claude_sessions = importlib.util.module_from_spec(spec)
sys.modules[loader.name] = claude_sessions
loader.exec_module(claude_sessions)


class SessionNameTests(unittest.TestCase):
    def write_session(self, records):
        temp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(temp_dir.cleanup)
        path = pathlib.Path(temp_dir.name) / "session-id.jsonl"
        path.write_text(
            "".join(json.dumps(record, ensure_ascii=False) + "\n" for record in records),
            encoding="utf-8",
        )
        return path

    def test_ai_title_is_used_instead_of_first_prompt(self):
        path = self.write_session(
            [
                {
                    "sessionId": "session-id",
                    "cwd": "/tmp/project",
                    "type": "user",
                    "message": {"role": "user", "content": "A very long first prompt"},
                },
                {"sessionId": "session-id", "type": "ai-title", "aiTitle": "修复 pane 跳转"},
            ]
        )

        session = claude_sessions.scan_one(path, set())

        self.assertEqual(session.name, "修复 pane 跳转")

    def test_explicit_title_wins_over_ai_title_and_slug(self):
        path = self.write_session(
            [
                {"sessionId": "session-id", "slug": "quiet-copper-otter"},
                {"sessionId": "session-id", "aiTitle": "Generated name"},
                {"sessionId": "session-id", "title": "My custom name"},
            ]
        )

        session = claude_sessions.scan_one(path, set())

        self.assertEqual(session.name, "My custom name")

    def test_slug_and_first_prompt_are_fallbacks(self):
        slug_path = self.write_session(
            [{"sessionId": "session-id", "slug": "quiet-copper-otter"}]
        )
        prompt_path = self.write_session(
            [
                {
                    "sessionId": "session-id",
                    "message": {"role": "user", "content": "Fallback prompt"},
                }
            ]
        )

        self.assertEqual(
            claude_sessions.scan_one(slug_path, set()).name, "quiet-copper-otter"
        )
        self.assertEqual(
            claude_sessions.scan_one(prompt_path, set()).name, "Fallback prompt"
        )

    def test_window_name_supports_unicode_session_names(self):
        session = claude_sessions.Session(
            file=pathlib.Path("session.jsonl"),
            session_id="session-id",
            cwd="/tmp/project",
            project="project",
            name="修复 pane / 跳转",
            updated=0,
            message_count=0,
            size_bytes=0,
            status="ready",
        )

        self.assertEqual(claude_sessions.window_name(session), "修复-pane-跳转")

    def test_disappearing_session_file_is_ignored(self):
        temp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(temp_dir.cleanup)
        missing = pathlib.Path(temp_dir.name) / "missing.jsonl"
        self.assertIsNone(claude_sessions.scan_one(missing, set()))


if __name__ == "__main__":
    unittest.main()
