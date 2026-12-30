import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import agent_workspace as aw


def row(**kwargs):
    base = dict.fromkeys(aw.FIELDS, "")
    base.update({"pane_id":"%1","session_id":"$1","window_id":"@1","pane_dead":"0",
                 "pane_current_command":"claude","@agent_kind":"Claude","@agent_session_id":"abc",
                 "@agent_status":"running","@agent_started_at":"100","@agent_updated_at":"130",
                 "pane_current_path":"/tmp/project with spaces"})
    base.update(kwargs)
    return base


class WorkspaceTests(unittest.TestCase):
    def test_exact_matching(self):
        self.assertIsNotNone(aw.active_match("Claude","abc",[row()]))
        self.assertIsNone(aw.active_match("Pi","abc",[row()]))
        self.assertIsNone(aw.active_match("Claude","ab",[row()]))
        self.assertIsNone(aw.active_match("Claude","abc",[row(pane_current_command="zsh")]))
        self.assertIsNone(aw.active_match("Claude","abc",[row(pane_dead="1")]))
        with self.assertRaises(RuntimeError):
            aw.active_match("Claude","abc",[row(),row(pane_id="%2")])
        registered = row(pane_current_command="node", **{"@agent_resume_pid":str(os.getpid())})
        self.assertEqual(aw.active_match("Claude","abc",[registered]), registered)

    def test_elapsed_and_pending(self):
        rows = [row(**{"@agent_status":"done","@agent_unread":"0"}),
                row(pane_id="%2", **{"@agent_status":"input","@op_question_pending":"1","@agent_unread":"0"})]
        records = aw.tasks(rows, now=180)
        self.assertEqual([r["status"] for r in records],["input","done"])
        self.assertEqual([r["elapsed_seconds"] for r in records],[80,30])
        self.assertTrue(records[0]["pending"])
        self.assertFalse(records[0]["unread"])

    def test_preset_arguments_are_literal(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp)/"presets.json"
            p.write_text(json.dumps([{"name":"one", "agent":"Codex", "args":["--model","foo bar","; echo nope"]}]))
            with patch.dict(os.environ,{"AGENT_PANE_PRESETS":str(p),"TMUX_ORIGIN_PANE":"%42"}), \
                 patch.object(aw,"choose",side_effect=["0\tproject","0\tone","right","Use existing directory"]), \
                 patch.object(aw,"projects",return_value=[tmp]), patch.object(aw.shutil,"which",return_value="codex"), \
                 patch.object(aw,"tmux") as call:
                aw.launch()
                call.assert_called_once_with("split-window","-h","-t","%42","-c",tmp,"env","codex","--model","foo bar","; echo nope")

    def test_worktree_cancel_is_noop(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ,{"TMUX_ORIGIN_PANE":"%42"}), \
            patch.object(aw,"choose",side_effect=["0\tproject","0\tClaude","right",""]), \
            patch.object(aw,"projects",return_value=[tmp]), patch.object(aw,"presets",return_value=[{"name":"Claude","agent":"Claude"}]), \
            patch.object(aw.shutil,"which",return_value="claude"), patch.object(aw,"tmux") as call:
            aw.launch()
            call.assert_not_called()
