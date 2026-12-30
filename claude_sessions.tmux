#!/usr/bin/env python3
"""tmux session picker with shared agent history and a legacy Claude manager."""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import pathlib
import re
import shlex
import shutil
import sqlite3
import subprocess
import sys
import unicodedata
from collections import deque
from dataclasses import dataclass
from typing import Iterable

import session_providers
import agent_workspace
from session_history import HistoryEntry, SessionTrash


HOME = pathlib.Path.home()
CLAUDE_DIR = pathlib.Path(os.environ.get("CLAUDE_CONFIG_DIR", HOME / ".claude")).expanduser()
PROJECTS_DIR = CLAUDE_DIR / "projects"
TRASH_DIR = pathlib.Path(
    os.environ.get(
        "CLAUDE_SESSION_TRASH_DIR",
        HOME / ".local" / "share" / "tmux-claude-sessions" / "trash",
    )
).expanduser()
CACHE_DIR = pathlib.Path(
    os.environ.get(
        "AGENT_PANE_CACHE_DIR",
        pathlib.Path(os.environ.get("XDG_CACHE_HOME", HOME / ".cache")) / "agent-pane",
    )
).expanduser()
SESSION_INDEX = CACHE_DIR / "claude-session-index.json"

AGENT_DATA_DIR = pathlib.Path(
    os.environ.get(
        "AGENT_PANE_DATA_DIR",
        pathlib.Path(os.environ.get("XDG_DATA_HOME", HOME / ".local" / "share")) / "agent-pane",
    )
).expanduser()
AGENT_TRASH = SessionTrash(AGENT_DATA_DIR / "session-trash.sqlite3")


@dataclass
class Session:
    file: pathlib.Path
    session_id: str
    cwd: str
    project: str
    name: str
    updated: float
    message_count: int
    size_bytes: int
    status: str


@dataclass
class TrashEntry:
    directory: pathlib.Path
    file: pathlib.Path
    session_id: str
    source_path: pathlib.Path
    project_path: str
    deleted_at: str


def run(args: list[str], **kwargs) -> subprocess.CompletedProcess:
    return subprocess.run(args, text=True, **kwargs)


def command_exists(name: str) -> bool:
    return shutil.which(name) is not None


def human_size(size: int) -> str:
    if size >= 1024 * 1024:
        return f"{size / (1024 * 1024):.1f} MB"
    if size >= 1024:
        return f"{size / 1024:.1f} KB"
    return f"{size} B"


def fmt_time(epoch: float) -> str:
    return dt.datetime.fromtimestamp(epoch).strftime("%Y-%m-%d %H:%M")


def clean_cell(value: str, limit: int = 120) -> str:
    value = re.sub(r"\s+", " ", value).strip().replace("\t", " ")
    if len(value) > limit:
        return value[: limit - 1] + "…"
    return value


def display_width(value: str) -> int:
    width = 0
    for char in value:
        if unicodedata.combining(char):
            continue
        width += 2 if unicodedata.east_asian_width(char) in ("F", "W") else 1
    return width


def fit(value: str, width: int) -> str:
    value = clean_cell(value, width * 2)
    result = ""
    current = 0
    for char in value:
        char_width = 2 if unicodedata.east_asian_width(char) in ("F", "W") else 1
        if current + char_width > width:
            break
        result += char
        current += char_width
    if result != value and width > 1:
        while display_width(result) > width - 1:
            result = result[:-1]
        result += "…"
    return result + (" " * max(0, width - display_width(result)))


def is_noise_message(body: str) -> bool:
    body = body.strip()
    return (
        body.startswith("<local-command-caveat>")
        or body.startswith("<local-command-stdout>")
        or body.startswith("<local-command-stderr>")
        or body.startswith("<command-name>")
    )


def content_text(content) -> str:
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        parts: list[str] = []
        for item in content:
            if isinstance(item, str):
                parts.append(item)
            elif isinstance(item, dict):
                item_type = item.get("type")
                if item_type in (None, "text"):
                    text = item.get("text")
                    if isinstance(text, str):
                        parts.append(text)
        return "\n".join(parts)
    return ""


def message_role(record: dict) -> str:
    message = record.get("message")
    if isinstance(message, dict) and isinstance(message.get("role"), str):
        return message["role"]
    if isinstance(record.get("role"), str):
        return record["role"]
    return ""


def message_body(record: dict) -> str:
    message = record.get("message")
    if isinstance(message, dict):
        return content_text(message.get("content"))
    return content_text(record.get("content") or record.get("text"))


def parse_timestamp(value: object) -> float | None:
    if not isinstance(value, str) or not value:
        return None
    try:
        return dt.datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


def project_from_cwd(cwd: str, file: pathlib.Path) -> str:
    if cwd:
        name = pathlib.Path(cwd).name
        if name:
            return name
    parent = file.parent
    while parent != PROJECTS_DIR and parent.parent != parent:
        if parent.parent == PROJECTS_DIR:
            return parent.name
        parent = parent.parent
    return file.parent.name


def iter_session_files() -> Iterable[pathlib.Path]:
    if not PROJECTS_DIR.exists():
        return []
    return (
        path
        for path in PROJECTS_DIR.rglob("*.jsonl")
        if "/subagents/" not in path.as_posix()
    )


def active_session_ids() -> set[str]:
    if not command_exists("tmux"):
        return set()
    proc = run(
        ["tmux", "list-panes", "-a", "-F", "#{@claude_session_id}"],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
    )
    if proc.returncode != 0:
        return set()
    return {line.strip() for line in proc.stdout.splitlines() if line.strip()}


def scan_one(file: pathlib.Path, active_ids: set[str]) -> Session | None:
    try:
        stat = file.stat()
    except OSError:
        # A transcript can disappear between discovery and a Ctrl-r reload.
        return None
    session_id = file.stem
    cwd = ""
    explicit_name = ""
    ai_name = ""
    slug = ""
    first_prompt = ""
    updated = stat.st_mtime
    message_count = 0

    try:
        with file.open("r", encoding="utf-8", errors="replace") as handle:
            for line in handle:
                line = line.strip()
                if not line:
                    continue
                try:
                    record = json.loads(line)
                except json.JSONDecodeError:
                    continue
                if not isinstance(record, dict):
                    continue
                if isinstance(record.get("sessionId"), str):
                    session_id = record["sessionId"]
                if not cwd and isinstance(record.get("cwd"), str):
                    cwd = record["cwd"]
                # Claude's resume picker uses its generated/custom session
                # title, not the first prompt. Keep the prompt only as a
                # fallback for older transcripts without title metadata.
                for key in ("customTitle", "title", "sessionName"):
                    value = record.get(key)
                    if isinstance(value, str) and clean_cell(value):
                        explicit_name = clean_cell(value, 90)
                value = record.get("aiTitle")
                if isinstance(value, str) and clean_cell(value):
                    ai_name = clean_cell(value, 90)
                value = record.get("slug")
                if isinstance(value, str) and clean_cell(value):
                    slug = clean_cell(value, 90)
                ts = parse_timestamp(record.get("timestamp"))
                if ts is not None:
                    updated = max(updated, ts)
                role = message_role(record)
                if role in ("user", "assistant"):
                    body = clean_cell(message_body(record), 500)
                    if body and not is_noise_message(body):
                        message_count += 1
                        if not first_prompt and role == "user":
                            first_prompt = clean_cell(body, 90)
    except OSError:
        return None

    name = explicit_name or ai_name or slug or first_prompt or session_id
    if session_id in active_ids:
        status = "active"
    elif cwd and pathlib.Path(cwd).exists():
        status = "ready"
    else:
        status = "missing"

    return Session(
        file=file,
        session_id=session_id,
        cwd=cwd,
        project=project_from_cwd(cwd, file),
        name=name,
        updated=updated,
        message_count=message_count,
        size_bytes=stat.st_size,
        status=status,
    )


def scan_sessions() -> list[Session]:
    active_ids = active_session_ids()
    try:
        cached = json.loads(SESSION_INDEX.read_text(encoding="utf-8"))
        if not isinstance(cached, dict):
            cached = {}
    except (OSError, ValueError, TypeError):
        cached = {}
    refreshed = {}
    sessions = []
    for file in iter_session_files():
        try:
            stat = file.stat()
        except OSError:
            continue
        signature = f"{stat.st_mtime_ns}:{stat.st_size}"
        record = cached.get(str(file))
        session = None
        if isinstance(record, dict) and record.get("signature") == signature:
            try:
                cwd = str(record.get("cwd") or "")
                session_id = str(record["session_id"])
                if session_id in active_ids:
                    status = "active"
                elif cwd and pathlib.Path(cwd).exists():
                    status = "ready"
                else:
                    status = "missing"
                session = Session(
                    file=file,
                    session_id=session_id,
                    cwd=cwd,
                    project=str(record["project"]),
                    name=str(record["name"]),
                    updated=float(record["updated"]),
                    message_count=int(record["message_count"]),
                    size_bytes=stat.st_size,
                    status=status,
                )
            except (KeyError, TypeError, ValueError):
                session = None
        if session is None:
            session = scan_one(file, active_ids)
        if session is not None:
            sessions.append(session)
            refreshed[str(file)] = {
                "signature": signature,
                "session_id": session.session_id,
                "cwd": session.cwd,
                "project": session.project,
                "name": session.name,
                "updated": session.updated,
                "message_count": session.message_count,
            }
    try:
        CACHE_DIR.mkdir(parents=True, exist_ok=True)
        temp_index = SESSION_INDEX.with_name(f"{SESSION_INDEX.name}.{os.getpid()}.tmp")
        temp_index.write_text(
            json.dumps(refreshed, ensure_ascii=False, separators=(",", ":")) + "\n",
            encoding="utf-8",
        )
        temp_index.replace(SESSION_INDEX)
    except OSError:
        pass
    rank = {"active": 0, "ready": 1, "missing": 2}
    sessions.sort(key=lambda s: (rank.get(s.status, 9), -s.updated, s.project.lower()))
    return sessions


def print_list() -> None:
    for session in scan_sessions():
        short_id = session.session_id[:8]
        project_path = session.cwd or str(session.file.parent)
        visible = (
            f"{short_id:<8}  "
            f"{fmt_time(session.updated):<16}  "
            f"{session.status:<7}  "
            f"{fit(project_path, 46)}  "
            f"{fit(session.name, 44)}  "
            f"{session.message_count:>4}  "
            f"{human_size(session.size_bytes):>9}"
        )
        row = [
            str(session.file),
            visible,
            session.session_id,
        ]
        print("\t".join(row))


def preview(file_value: str) -> None:
    file = pathlib.Path(file_value)
    if not file.exists():
        print("Session file not found.")
        return
    session = scan_one(file, active_session_ids())
    if session is None:
        print("Unable to read session.")
        return

    # For a live Claude session, use the exact same source as the pane
    # navigator. This preserves terminal prompts, colors, wrapping, tool
    # output, and the current scrollback instead of reconstructing it from
    # the JSONL transcript.
    if command_exists("tmux"):
        proc = run(
            [
                "tmux",
                "list-panes",
                "-a",
                "-F",
                "#{pane_id}\t#{@claude_session_id}",
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        )
        if proc.returncode == 0:
            for line in proc.stdout.splitlines():
                pane_id, _, pane_session_id = line.partition("\t")
                if pane_session_id.strip() != session.session_id:
                    continue
                try:
                    pane_height = int(
                        run(
                            ["tmux", "display-message", "-t", pane_id, "-p", "#{pane_height}"],
                            stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL,
                        ).stdout.strip()
                    )
                except (TypeError, ValueError):
                    pane_height = 0
                try:
                    preview_lines = int(os.environ.get("FZF_PREVIEW_LINES", "0"))
                except ValueError:
                    preview_lines = 0
                start = max(0, pane_height - preview_lines) if preview_lines else 0
                capture = run(
                    [
                        "tmux",
                        "capture-pane",
                        "-pe",
                        "-S",
                        str(start),
                        "-t",
                        pane_id,
                    ],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL,
                )
                if capture.returncode == 0:
                    print(capture.stdout, end="")
                    return

    messages: list[tuple[str, str]] = []
    try:
        with file.open("r", encoding="utf-8", errors="replace") as handle:
            for line in handle:
                try:
                    record = json.loads(line)
                except json.JSONDecodeError:
                    continue
                if not isinstance(record, dict):
                    continue
                role = message_role(record)
                if role not in ("user", "assistant"):
                    continue
                body = message_body(record).rstrip()
                if not body or is_noise_message(body):
                    continue
                if len(body) > 4000:
                    body = body[:4000] + "\n…"
                messages.append((role, body))
    except OSError as exc:
        print(exc)
        return

    for role, body in messages[-18:]:
        label = "User" if role == "user" else "Claude"
        color = "\033[36m" if role == "user" else "\033[32m"
        print(f"{color}{label}\033[0m")
        print(body)
        print()


def read_session_by_file(file_value: str) -> Session:
    session = scan_one(pathlib.Path(file_value), active_session_ids())
    if session is None:
        raise RuntimeError(f"cannot read session: {file_value}")
    return session


def shell_quote(value: str) -> str:
    return shlex.quote(value)


def claude_command(session: Session) -> str:
    sid = shell_quote(session.session_id)
    return f"tmux set-option -p @claude_session_id {sid}; exec claude --resume {sid}"


def window_name(session: Session) -> str:
    raw = session.name or session.project or "claude"
    return re.sub(r"[\s/:\\]+", "-", clean_cell(raw, 40)).strip("-.") or "claude"


def open_session(session: Session, mode: str) -> None:
    open_command(claude_command(session), session.cwd, window_name(session), mode)


def open_command(cmd: str, cwd: str, name: str, mode: str) -> None:
    cwd = cwd if cwd and pathlib.Path(cwd).is_dir() else str(HOME)
    origin = os.environ.get("TMUX_ORIGIN_PANE", "")
    if mode == "window":
        target = []
        if origin:
            session_id = run(
                ["tmux", "display-message", "-p", "-t", origin, "#{session_id}"],
                capture_output=True, check=True,
            ).stdout.strip()
            target = ["-t", f"{session_id}:"]
        run(["tmux", "new-window", *target, "-c", cwd, "-n", name, cmd], check=True)
    elif mode in ("split_h", "split_v"):
        direction = "-h" if mode == "split_h" else "-v"
        target = ["-t", origin] if origin else []
        run(["tmux", "split-window", direction, *target, "-c", cwd, cmd], check=True)
    elif mode == "current":
        if not origin:
            raise RuntimeError("TMUX_ORIGIN_PANE is not set")
        typed = f"cd {shell_quote(cwd)} && {cmd}"
        run(["tmux", "send-keys", "-t", origin, "-l", "--", typed], check=True)
        run(["tmux", "send-keys", "-t", origin, "C-m"], check=True)
    else:
        raise RuntimeError(f"unknown open mode: {mode}")


def trash_session(session: Session) -> pathlib.Path:
    if session.status == "active":
        raise RuntimeError(f"cannot delete active session: {session.session_id}")
    stamp = dt.datetime.now().strftime("%Y%m%d-%H%M%S-%f")
    dest_dir = TRASH_DIR / f"{stamp}-{session.session_id}"
    dest_dir.mkdir(parents=True, exist_ok=False)
    dest_file = dest_dir / session.file.name
    metadata = {
        "session_id": session.session_id,
        "source_path": str(session.file),
        "project_path": session.cwd,
        "deleted_at": dt.datetime.now().isoformat(timespec="seconds"),
    }
    try:
        (dest_dir / "metadata.json").write_text(
            json.dumps(metadata, ensure_ascii=False, indent=2) + "\n",
            encoding="utf-8",
        )
        shutil.move(str(session.file), str(dest_file))
    except Exception:
        shutil.rmtree(dest_dir, ignore_errors=True)
        raise
    return dest_dir


def delete_session_permanently(session: Session) -> None:
    if session.status == "active":
        raise RuntimeError(f"cannot delete active session: {session.session_id}")
    session.file.unlink()


def scan_trash() -> list[TrashEntry]:
    if not TRASH_DIR.exists():
        return []
    entries = []
    for metadata_file in TRASH_DIR.glob("*/metadata.json"):
        try:
            metadata = json.loads(metadata_file.read_text(encoding="utf-8"))
            directory = metadata_file.parent
            files = [path for path in directory.glob("*.jsonl") if path.is_file()]
            if not files:
                continue
            entries.append(
                TrashEntry(
                    directory=directory,
                    file=files[0],
                    session_id=str(metadata.get("session_id") or files[0].stem),
                    source_path=pathlib.Path(str(metadata["source_path"])),
                    project_path=str(metadata.get("project_path") or ""),
                    deleted_at=str(metadata.get("deleted_at") or ""),
                )
            )
        except (OSError, ValueError, KeyError, TypeError):
            continue
    entries.sort(key=lambda entry: entry.deleted_at, reverse=True)
    return entries


def restore_trash(entry: TrashEntry) -> pathlib.Path:
    if entry.source_path.exists():
        raise RuntimeError(f"restore target already exists: {entry.source_path}")
    entry.source_path.parent.mkdir(parents=True, exist_ok=True)
    shutil.move(str(entry.file), str(entry.source_path))
    shutil.rmtree(entry.directory)
    return entry.source_path


def delete_trash(entry: TrashEntry) -> None:
    shutil.rmtree(entry.directory)


def trash_ui() -> None:
    entries = scan_trash()
    if not entries:
        print("Trash is empty.")
        input("Press Enter to return to sessions...")
        return

    rows = []
    by_directory = {}
    for entry in entries:
        key = str(entry.directory)
        by_directory[key] = entry
        project = pathlib.Path(entry.project_path).name if entry.project_path else "unknown"
        visible = f"{entry.deleted_at:<19}  {entry.session_id[:12]:<12}  {fit(project, 24)}  {entry.source_path}"
        rows.append(f"{key}\t{visible}")

    script = pathlib.Path(__file__).resolve()
    preview_cmd = f"{shell_quote(str(script))} --preview {{1}}/*.jsonl"
    proc = run(
        [
            "fzf",
            "--layout=reverse",
            "--info=inline",
            "--border=rounded",
            "--border-label= Enter restore  Ctrl-x delete permanently  Esc return ",
            "--delimiter=\t",
            "--with-nth=2",
            "--expect=enter,ctrl-x",
            "--prompt=Trash > ",
            f"--preview={preview_cmd}",
            "--preview-window=down:55%",
        ],
        input="\n".join(rows) + "\n",
        stdout=subprocess.PIPE,
    )
    if proc.returncode != 0 or not proc.stdout.strip():
        return
    lines = proc.stdout.splitlines()
    key = lines[0].strip()
    if len(lines) < 2:
        return
    entry = by_directory.get(lines[1].split("\t", 1)[0])
    if entry is None:
        return
    if key in ("", "enter"):
        restored = restore_trash(entry)
        print(f"Restored to {restored}")
    elif key == "ctrl-x":
        confirm = input(f"Permanently delete {entry.session_id}? Type y to confirm: ").strip().lower()
        if confirm == "y":
            delete_trash(entry)
            print("Trash entry permanently deleted.")
    input("Press Enter to return to sessions...")


def copy_id(file_value: str) -> None:
    session = read_session_by_file(file_value)
    if command_exists("pbcopy"):
        proc = run(["pbcopy"], input=session.session_id)
        if proc.returncode == 0:
            return
    print(session.session_id)


def ensure_deps() -> None:
    missing = [name for name in ("fzf", "tmux", "claude") if not command_exists(name)]
    if missing:
        print("Missing dependencies: " + ", ".join(missing), file=sys.stderr)
        sys.exit(1)
    if not PROJECTS_DIR.exists():
        print(f"Claude projects directory not found: {PROJECTS_DIR}", file=sys.stderr)
        sys.exit(1)


def fzf_ui() -> None:
    ensure_deps()
    script = pathlib.Path(__file__).resolve()
    list_cmd = f"{shell_quote(str(script))} --list"
    preview_cmd = f"{shell_quote(str(script))} --preview {{1}}"
    copy_cmd = f"{shell_quote(str(script))} --copy-id {{1}}"

    env = os.environ.copy()
    env["FZF_DEFAULT_COMMAND"] = list_cmd
    proc = run(
        [
            "fzf",
            "--ansi",
            "--layout=reverse",
            "--info=inline",
            "--padding=1",
            "--border=rounded",
            "--border-label= Enter window  Ctrl-v right  Ctrl-s bottom  Ctrl-o origin  Ctrl-x trash  Ctrl-z trash manager  Ctrl-y copy  Ctrl-r refresh  Alt-p preview ",
            "--border-label-pos=2:bottom",
            "--input-border=rounded",
            "--input-label= Search Claude sessions ",
            "--list-border=rounded",
            "--list-label= Sessions ",
            "--preview-border=rounded",
            "--preview-label= Preview ",
            "--preview-window=down:55%",
            "--multi",
            "--gutter= ",
            "--scrollbar=│",
            "--prompt=Claude > ",
            "--pointer= ",
            "--marker=● ",
            "--color=bg:-1,bg+:#292e42,gutter:-1,fg:#a9b1d6,fg+:#c0caf5,hl:#7dcfff,hl+:#7dcfff,header:#737aa2,info:#7aa2f7,prompt:#7dcfff,pointer:#bb9af7,marker:#9ece6a,spinner:#e0af68,border:#3b4261,label:#7aa2f7,preview-bg:-1",
            "--delimiter=\t",
            "--with-nth=2",
            "--nth=2,3",
            "--header=ID        UPDATED           STATUS   PROJECT PATH                                    NAME                                            MSG       SIZE",
            f"--preview={preview_cmd}",
            "--expect=enter,ctrl-v,ctrl-s,ctrl-o,ctrl-x,ctrl-z",
            "--bind=ctrl-i:toggle",
            "--bind=ctrl-x:select+accept",
            "--bind=alt-p:toggle-preview",
            f"--bind=ctrl-r:reload({list_cmd})",
            f"--bind=ctrl-y:execute-silent({copy_cmd})",
        ],
        env=env,
        stdout=subprocess.PIPE,
    )
    if proc.returncode != 0 or not proc.stdout.strip():
        return

    lines = proc.stdout.splitlines()
    key = lines[0].strip()
    rows = lines[1:]
    if key == "ctrl-z":
        trash_ui()
        os.execv(sys.executable, [sys.executable, str(script)])
    row = rows[0] if rows else ""
    if not row:
        return
    file_value = row.split("\t", 1)[0]
    session = read_session_by_file(file_value)

    if key == "ctrl-x":
        sessions = []
        seen_files = set()
        for selected_row in rows:
            selected_file = selected_row.split("\t", 1)[0]
            if selected_file in seen_files:
                continue
            seen_files.add(selected_file)
            try:
                sessions.append(read_session_by_file(selected_file))
            except RuntimeError:
                continue
        if not sessions:
            sessions = [session]
        active = [selected_session for selected_session in sessions if selected_session.status == "active"]
        if active:
            print()
            print("Active Claude sessions cannot be deleted:")
            for selected_session in active:
                print(f"- {selected_session.session_id}: {selected_session.name}")
            input("Press Enter to return to sessions...")
            os.execv(sys.executable, [sys.executable, str(script)])
        print()
        print(f"Delete {len(sessions)} Claude session(s):")
        for selected_session in sessions[:8]:
            print(f"- {selected_session.project}: {selected_session.name}")
        if len(sessions) > 8:
            print(f"- ... and {len(sessions) - 8} more")
        print()
        choice = input("[t]rash  [d]elete permanently  [Enter] cancel: ").strip().lower()
        if choice not in ("t", "d"):
            os.execv(sys.executable, [sys.executable, str(script)])
        print()
        confirm = input("Type y to confirm: ").strip().lower()
        if confirm == "y":
            for selected_session in sessions:
                if choice == "t":
                    trash_session(selected_session)
                else:
                    delete_session_permanently(selected_session)
            print(
                f"{'Moved to trash' if choice == 't' else 'Permanently deleted'} "
                f"{len(sessions)} session(s)."
            )
            input("Press Enter to return to sessions...")
        os.execv(sys.executable, [sys.executable, str(script)])
        return

    mode_by_key = {
        "": "window",
        "enter": "window",
        "ctrl-v": "split_h",
        "ctrl-s": "split_v",
        "ctrl-o": "current",
    }
    open_session(session, mode_by_key.get(key, "window"))


def history_entries() -> Iterable[HistoryEntry]:
    for session in scan_sessions():
        yield HistoryEntry("Claude", str(session.file), session.session_id, session.cwd,
                           session.name, session.updated, session.status)
    for session in session_providers.scan():
        yield HistoryEntry(session.agent, session.ref, session.session_id, session.cwd,
                           session.name, session.updated)


def list_all_agents(in_trash: bool = False) -> None:
    trashed = AGENT_TRASH.entries()
    if in_trash:
        entries = trashed
    else:
        hidden = {entry.identity for entry in trashed}
        entries = [entry for entry in history_entries() if entry.identity not in hidden]
    for entry in sorted(entries, key=lambda row: row.updated, reverse=True):
        key = json.dumps([entry.agent, entry.ref, entry.session_id], ensure_ascii=True, separators=(",", ":"))
        print(f"{key}\t{fit(entry.agent, 10)}  {fmt_time(entry.updated)}  {fit(entry.name, 46)}  "
              f"{clean_cell(entry.cwd, 55)}  {clean_cell(entry.session_id)} {entry.status}".rstrip())


def parse_agent_key(key: str) -> tuple[str, str, str]:
    value = json.loads(key)
    if not isinstance(value, list) or len(value) != 3 or not all(isinstance(item, str) for item in value):
        raise ValueError("Invalid session selection")
    return value[0], value[1], value[2]


def trash_agents(keys: list[str]) -> None:
    selected = {(agent, sid) for agent, _, sid in map(parse_agent_key, keys)}
    entries = [entry for entry in history_entries() if entry.identity in selected]
    AGENT_TRASH.add(entries)


def preview_agent(key: str) -> None:
    agent, ref, sid = parse_agent_key(key)
    if agent == "Claude":
        preview(ref)
        return
    session = session_providers.get(agent, ref)
    if session is None or session.session_id != sid:
        print("Session is no longer available.")
        return
    print(f"{agent}: {clean_cell(session.name)}")
    print(f"{clean_cell(session.cwd)}  {clean_cell(session.session_id)}\n")
    messages = deque(session_providers.preview_messages(session), maxlen=18)
    if not messages:
        print("No transcript preview available.")
    for role, body in messages:
        label = "User" if role == "user" else agent
        # Transcript content is data. Strip control characters before handing it to fzf.
        safe_body = "".join(c for c in body[:4000] if c in "\n\t" or c.isprintable())
        print(f"{label}\n{safe_body}\n")


def open_agent(key: str, mode: str) -> None:
    agent, ref, sid = parse_agent_key(key)
    if mode == "window":
        active = agent_workspace.active_match(agent, sid)
        if active:
            agent_workspace.focus(active)
            return
    if agent == "Claude":
        if not command_exists("claude"):
            raise RuntimeError("Claude Code CLI (claude) is not on PATH.")
        session = read_session_by_file(ref)
        if session.session_id != sid:
            raise RuntimeError("Session is no longer available.")
        open_command(shlex.join([str(pathlib.Path(__file__).resolve().parent / "scripts" / "resume_agent.sh"), agent, sid, "claude", "--resume", sid]), session.cwd, window_name(session), mode)
        return
    session = session_providers.get(agent, ref)
    if session is None or session.session_id != sid:
        raise RuntimeError("Session is no longer available.")
    argv = session.argv()
    if not command_exists(argv[0]):
        raise RuntimeError(f"{agent} CLI ({argv[0]}) is not on PATH.")
    if not session.cwd or not pathlib.Path(session.cwd).is_dir():
        raise RuntimeError(f"Session working directory is missing: {session.cwd or '(unknown)'}")
    name = re.sub(r"[\s/:\\]+", "-", clean_cell(session.name, 40)).strip("-.") or argv[0]
    open_command(shlex.join([str(pathlib.Path(__file__).resolve().parent / "scripts" / "resume_agent.sh"), agent, sid, *argv]), session.cwd, name, mode)


def run_agent_picker(script: str, in_trash: bool) -> tuple[str, list[str]]:
    list_cmd = f"{script} {'--list-agent-trash' if in_trash else '--list-agents'}"
    label = "Session trash" if in_trash else "Agent sessions"
    shortcuts = (
        "Enter restore  Tab select  Ctrl-z sessions  Ctrl-r refresh"
        if in_trash else
        "Enter resume  Ctrl-v right  Ctrl-s below  Ctrl-o origin  Tab select  Ctrl-x trash  Ctrl-z view trash  Ctrl-y copy ID"
    )
    keys = "enter,ctrl-z" if in_trash else "enter,ctrl-v,ctrl-s,ctrl-o,ctrl-x,ctrl-z,ctrl-y"
    date_label = "TRASHED" if in_trash else "UPDATED"
    proc = run(
        [
            "fzf", "--layout=reverse", "--info=inline", "--padding=1", "--border=rounded", "--multi",
            f"--border-label= {shortcuts} ", "--border-label-pos=2:bottom",
            f"--input-border=rounded", f"--input-label= Search {label.lower()} ",
            "--list-border=rounded", f"--list-label= {label} ", "--preview-border=rounded",
            "--preview-window=down:55%", "--delimiter=\t", "--with-nth=2..",
            f"--header=AGENT       {date_label:<16}  SESSION                                        PROJECT / ID",
            f"--expect={keys}", f"--preview={script} --preview-agent {{1}}",
            f"--bind=alt-p:toggle-preview,ctrl-r:reload({list_cmd})",
        ],
        env={**os.environ, "FZF_DEFAULT_COMMAND": list_cmd}, stdout=subprocess.PIPE,
    )
    lines = proc.stdout.splitlines()
    if proc.returncode not in (0, 1) or not lines:
        return "cancel", []
    return lines[0], [row.split("\t", 1)[0] for row in lines[1:] if row]


def all_agents_ui() -> None:
    missing = [name for name in ("fzf", "tmux") if not command_exists(name)]
    if missing:
        raise RuntimeError("Missing dependencies: " + ", ".join(missing))
    script = shlex.join([sys.executable, str(pathlib.Path(__file__).resolve())])
    modes = {"ctrl-v": "split_h", "ctrl-s": "split_v", "ctrl-o": "current"}
    in_trash = False
    try:
        while True:
            key, rows = run_agent_picker(script, in_trash)
            if key == "ctrl-z":
                in_trash = not in_trash
                continue
            if not rows:
                return
            if in_trash:
                AGENT_TRASH.restore([(agent, sid) for agent, _, sid in map(parse_agent_key, rows)])
            elif key == "ctrl-x":
                trash_agents(rows)
            elif key == "ctrl-y":
                _, _, sid = parse_agent_key(rows[0])
                run(["tmux", "set-buffer", "--", sid], check=True)
            else:
                open_agent(rows[0], modes.get(key, "window"))
                return
    except (OSError, RuntimeError, ValueError, sqlite3.Error, subprocess.CalledProcessError) as exc:
        print(exc, file=sys.stderr)
        input("Press Enter to close...")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--list", action="store_true")
    parser.add_argument("--agents", action="store_true")
    parser.add_argument("--list-agents", action="store_true")
    parser.add_argument("--list-agent-trash", action="store_true")
    parser.add_argument("--preview-agent")
    parser.add_argument("--preview")
    parser.add_argument("--copy-id")
    args = parser.parse_args()

    if args.agents:
        all_agents_ui()
    elif args.list_agents or args.list_agent_trash:
        list_all_agents(in_trash=args.list_agent_trash)
    elif args.preview_agent:
        preview_agent(args.preview_agent)
    elif args.list:
        print_list()
    elif args.preview:
        preview(args.preview)
    elif args.copy_id:
        copy_id(args.copy_id)
    else:
        fzf_ui()


if __name__ == "__main__":
    main()
