"""Read saved sessions and build resume commands for agents other than Claude."""

from __future__ import annotations

import datetime as dt
import json
import math
import os
import pathlib
import shutil
import sqlite3
import subprocess
from contextlib import closing
from dataclasses import dataclass

HOME = pathlib.Path.home()


@dataclass
class SavedSession:
    agent: str
    ref: str
    session_id: str
    cwd: str
    name: str
    updated: float
    last_prompt: str = ""

    def argv(self) -> list[str]:
        if self.agent == "Pi":
            return ["pi", "--session", self.ref]
        if self.agent == "Codex":
            return ["codex", "resume", self.session_id]
        command, flag = {
            "OpenCode": ("opencode", "--session"),
            "ZCode": ("zcode", "--resume"),
            "Kimi Code": ("kimi", "--session"),
        }[self.agent]
        return [command, flag, self.session_id]


def directory(variable: str, default: pathlib.Path) -> pathlib.Path:
    return pathlib.Path(os.environ.get(variable) or default).expanduser()


def json_object(value: str) -> dict:
    try:
        obj = json.loads(value)
    except ValueError:
        return {}
    return obj if isinstance(obj, dict) else {}


def read_json(path: pathlib.Path) -> dict:
    try:
        return json_object(path.read_text(encoding="utf-8", errors="replace"))
    except OSError:
        return {}


def records(path: pathlib.Path):
    try:
        with path.open(encoding="utf-8", errors="replace") as handle:
            for line in handle:
                if record := json_object(line):
                    yield record
    except OSError:
        return


def text(value) -> str:
    return value if isinstance(value, str) else ""


def timestamp(value) -> float:
    if isinstance(value, (int, float)):
        seconds = value / 1000 if value > 10**11 else value
        return seconds if math.isfinite(seconds) and 0 <= seconds < 253402214400 else 0
    if isinstance(value, str):
        try:
            return dt.datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
        except (ValueError, OverflowError):
            pass
    return 0


def body(content) -> str:
    if isinstance(content, list):
        return "\n".join(
            text(part.get("text"))
            for part in content
            if isinstance(part, dict) and part.get("type") in ("text", "input_text", "output_text")
        ).strip()
    return text(content).strip()


def message(agent: str, record: dict) -> tuple[str, str]:
    if agent == "Pi":
        msg = record.get("message") if record.get("type") == "message" else None
    else:
        msg = record.get("payload") if record.get("type") == "response_item" else None
        if isinstance(msg, dict) and msg.get("type") != "message":
            return "", ""
    if not isinstance(msg, dict) or msg.get("role") not in ("user", "assistant"):
        return "", ""
    value = body(msg.get("content"))
    if value.startswith(("# AGENTS.md instructions", "<environment_context>", "<permissions instructions>")):
        return "", ""
    return msg["role"], value


def transcript_session(agent: str, file: pathlib.Path, title: str = "") -> SavedSession | None:
    with closing(records(file)) as stream:
        header = next(stream, {})
        if agent == "Pi" and header.get("type") == "session":
            meta = header
        elif agent == "Codex" and header.get("type") == "session_meta":
            meta = header.get("payload")
        else:
            return None
        if not isinstance(meta, dict) or not (sid := text(meta.get("id"))):
            return None

        first_prompt = ""
        if not title or agent == "Pi":
            for record in stream:
                if agent == "Pi" and record.get("type") == "session_info":
                    title = text(record.get("name")).strip() or title
                if not first_prompt:
                    role, value = message(agent, record)
                    if role == "user" and value:
                        first_prompt = value
                        if agent == "Codex":
                            break
    try:
        updated = file.stat().st_mtime
    except OSError:
        return None
    return SavedSession(agent, str(file.absolute()), sid, text(meta.get("cwd")), title or first_prompt or sid, updated)


def pi_root() -> pathlib.Path:
    agent_dir = directory("PI_CODING_AGENT_DIR", HOME / ".pi" / "agent")
    settings_dir = text(read_json(agent_dir / "settings.json").get("sessionDir"))
    return directory("PI_CODING_AGENT_SESSION_DIR", pathlib.Path(settings_dir) if settings_dir else agent_dir / "sessions")


def codex_home() -> pathlib.Path:
    return directory("CODEX_HOME", HOME / ".codex")


def cli_json(args: list[str], cwd: str | None = None):
    if not shutil.which(args[0]):
        return None
    try:
        result = subprocess.run(args, cwd=cwd, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=5)
        return json.loads(result.stdout) if result.returncode == 0 else None
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return None


def opencode_sessions():
    # The native command handles current versions and custom stores. Older
    # releases use a SQLite store whose sessions can be listed across projects.
    data_dir = directory("XDG_DATA_HOME", HOME / ".local" / "share") / "opencode"
    db = directory("OPENCODE_DB", data_dir / "opencode.db")
    rows = sqlite_sessions(db)
    seen = set()
    for sid, cwd, title, updated in rows:
        seen.add(sid)
        yield SavedSession("OpenCode", sid, sid, text(cwd), text(title) or sid, timestamp(updated))
    items = cli_json(["opencode", "session", "list", "--format", "json"])
    for item in items if isinstance(items, list) else []:
        if isinstance(item, dict) and (sid := text(item.get("id"))) and sid not in seen:
            yield SavedSession(
                "OpenCode", sid, sid, text(item.get("directory")), text(item.get("title")) or sid,
                timestamp(item.get("updated")),
            )


def zcode_db() -> pathlib.Path:
    cli_dir = directory("ZCODE_STORAGE_DIR", HOME / ".zcode") / "cli"
    config = read_json(cli_dir / "config.json").get("storage")
    configured = text(config.get("sessionDbPath")) if isinstance(config, dict) else ""
    default = pathlib.Path(os.environ.get("ZCODE_SESSION_DB") or configured or cli_dir / "db" / "db.sqlite")
    return directory("ZCODE_SESSION_DB_PATH", default)


def query_db(db: pathlib.Path, sql: str, params: tuple = ()) -> list:
    if not db.is_file():
        return []
    try:
        with closing(sqlite3.connect(db.resolve().as_uri() + "?mode=ro", uri=True, timeout=0.5)) as conn:
            return conn.execute(sql, params).fetchall()
    except sqlite3.Error:
        return []


def sqlite_sessions(db: pathlib.Path, sid: str | None = None) -> list:
    columns = {column[1] for column in query_db(db, "PRAGMA table_info(session)")}
    if not columns:
        return []
    sql = "SELECT id, directory, title, time_updated FROM session WHERE parent_id IS NULL"
    for column in ("time_archived", "time_deleted"):
        if column in columns:
            sql += f" AND {column} IS NULL"
    return query_db(db, sql + (" AND id = ?" if sid else ""), (sid,) if sid else ())


def zcode_sessions(sid: str | None = None):
    for key, cwd, title, updated in sqlite_sessions(zcode_db(), sid):
        yield SavedSession("ZCode", key, key, text(cwd), text(title) or key, timestamp(updated))


def kimi_sessions(sid: str | None = None):
    root = directory("KIMI_CODE_HOME", HOME / ".kimi-code")
    sessions_dir = (root / "sessions").resolve()

    def indexed_paths():
        for record in records(root / "session_index.jsonl"):
            key, path = text(record.get("sessionId")), text(record.get("sessionDir"))
            if key and path:
                yield key, pathlib.Path(path), text(record.get("workDir"))
        # Some releases keep their index in SQLite. The session files remain
        # the source of truth and can be read without starting Kimi.
        for state in sessions_dir.glob("*/*/state.json"):
            yield state.parent.name, state.parent, ""
        for state in sessions_dir.glob("*/*/session-meta/state.json"):
            yield state.parent.parent.name, state.parent.parent, ""

    seen = set()
    for key, path, cwd in indexed_paths():
        if (sid and sid != key) or key in seen:
            continue
        try:
            session_dir = path.resolve()
            if not session_dir.is_relative_to(sessions_dir) or session_dir.name != key:
                continue
            state_file = session_dir / "state.json"
            if not state_file.is_file():
                state_file = session_dir / "session-meta" / "state.json"
            updated = state_file.stat().st_mtime
        except (OSError, ValueError, RuntimeError):
            continue
        state = read_json(state_file)
        seen.add(key)
        if state.get("archived") or state.get("archivedAt"):
            continue
        prompt = text(state.get("lastPrompt"))
        custom = state.get("custom")
        custom_cwd = text(custom.get("cwd")) if isinstance(custom, dict) else ""
        cwd = cwd or text(state.get("cwd")) or text(state.get("workDir")) or custom_cwd
        yield SavedSession(
            "Kimi Code", key, key, cwd, text(state.get("title")) or prompt or key,
            timestamp(state.get("updatedAt")) or updated, prompt,
        )


def scan():
    for file in pi_root().rglob("*.jsonl"):
        if session := transcript_session("Pi", file):
            yield session
    root = codex_home()
    titles = {
        r["id"]: text(r.get("thread_name"))
        for r in records(root / "session_index.jsonl")
        if isinstance(r.get("id"), str)
    }
    for file in (root / "sessions").rglob("rollout-*.jsonl"):
        title = titles.get(file.stem[-36:], "")
        if session := transcript_session("Codex", file, title):
            yield session
    yield from opencode_sessions()
    yield from zcode_sessions()
    yield from kimi_sessions()


def get(agent: str, ref: str) -> SavedSession | None:
    if agent in ("Pi", "Codex"):
        return transcript_session(agent, pathlib.Path(ref))
    if agent == "OpenCode":
        return next((item for item in opencode_sessions() if item.ref == ref), None)
    if agent == "ZCode":
        return next(zcode_sessions(ref), None)
    if agent == "Kimi Code":
        return next(kimi_sessions(ref), None)
    return None


def preview_messages(session: SavedSession):
    agent = session.agent
    if agent in ("Pi", "Codex"):
        for record in records(pathlib.Path(session.ref)):
            role, value = message(agent, record)
            if role and value:
                yield role, value
    elif agent == "OpenCode":
        exported = cli_json(["opencode", "export", session.session_id])
        items = exported.get("messages") if isinstance(exported, dict) else None
        for item in items if isinstance(items, list) else []:
            if isinstance(item, dict) and isinstance(item.get("info"), dict):
                role = item["info"].get("role")
                if role in ("user", "assistant") and (value := body(item.get("parts"))):
                    yield role, value
    elif agent == "ZCode":
        rows = query_db(
            zcode_db(),
            "SELECT message.data, part.data FROM message JOIN part ON part.message_id = message.id "
            "WHERE message.session_id = ? ORDER BY message.time_created, part.time_created",
            (session.session_id,),
        )
        for msg, part in rows:
            meta, content = json_object(msg), json_object(part)
            role = meta.get("role")
            if role in ("user", "assistant") and content.get("type") == "text" and not content.get("synthetic"):
                if value := text(content.get("text")):
                    yield role, value
    elif session.last_prompt:
        yield "user", session.last_prompt
