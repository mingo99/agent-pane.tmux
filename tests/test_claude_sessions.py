#!/usr/bin/env python3

import importlib.machinery
import importlib.util
import json
import pathlib
import sys
import tempfile
import unittest
from unittest import mock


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


class SessionLifecycleTests(unittest.TestCase):
    def make_session(self, root, *, status="ready"):
        source = pathlib.Path(root) / "projects" / "project" / "session-id.jsonl"
        source.parent.mkdir(parents=True)
        source.write_text('{"sessionId":"session-id"}\n', encoding="utf-8")
        return claude_sessions.Session(
            file=source,
            session_id="session-id",
            cwd=str(pathlib.Path(root) / "project"),
            project="project",
            name="Test session",
            updated=0,
            message_count=1,
            size_bytes=source.stat().st_size,
            status=status,
        )

    def test_active_session_cannot_be_deleted(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            session = self.make_session(temp_dir, status="active")
            with self.assertRaisesRegex(RuntimeError, "active session"):
                claude_sessions.delete_session_permanently(session)
            with self.assertRaisesRegex(RuntimeError, "active session"):
                claude_sessions.trash_session(session)
            self.assertTrue(session.file.exists())

    def test_trash_entry_can_be_restored_to_original_path(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            session = self.make_session(temp_dir)
            trash_dir = pathlib.Path(temp_dir) / "trash"
            with mock.patch.object(claude_sessions, "TRASH_DIR", trash_dir):
                claude_sessions.trash_session(session)
                self.assertFalse(session.file.exists())
                entries = claude_sessions.scan_trash()
                self.assertEqual(len(entries), 1)
                restored = claude_sessions.restore_trash(entries[0])
            self.assertEqual(restored, session.file)
            self.assertTrue(session.file.exists())
            self.assertEqual(list(trash_dir.iterdir()), [])

    def test_session_index_reuses_unchanged_metadata(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            root = pathlib.Path(temp_dir)
            projects = root / "projects"
            session = self.make_session(temp_dir)
            cache_dir = root / "cache"
            index = cache_dir / "index.json"
            patches = (
                mock.patch.object(claude_sessions, "PROJECTS_DIR", projects),
                mock.patch.object(claude_sessions, "CACHE_DIR", cache_dir),
                mock.patch.object(claude_sessions, "SESSION_INDEX", index),
                mock.patch.object(claude_sessions, "active_session_ids", return_value=set()),
            )
            with patches[0], patches[1], patches[2], patches[3]:
                first = claude_sessions.scan_sessions()
                self.assertEqual(first[0].session_id, session.session_id)
                with mock.patch.object(
                    claude_sessions, "scan_one", side_effect=AssertionError("cache miss")
                ):
                    second = claude_sessions.scan_sessions()
            self.assertEqual(second[0].name, first[0].name)


if __name__ == "__main__":
    unittest.main()
