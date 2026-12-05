"""The plugin's shared trash. Native agent logs and databases remain untouched."""

from __future__ import annotations

import os
import sqlite3
import time
from contextlib import closing
from dataclasses import dataclass


@dataclass(frozen=True)
class HistoryEntry:
    agent: str
    ref: str
    session_id: str
    cwd: str
    name: str
    updated: float
    status: str = ""

    @property
    def identity(self) -> tuple[str, str]:
        return self.agent, self.session_id


class SessionTrash:
    def __init__(self, path):
        self.path = path

    def entries(self) -> list[HistoryEntry]:
        if not self.path.is_file():
            return []
        with closing(sqlite3.connect(self.path.resolve().as_uri() + "?mode=ro", uri=True)) as db:
            # sqlite creates the file before the initial transaction commits.
            if not db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='trash'").fetchone():
                return []
            rows = db.execute(
                "SELECT agent, ref, session_id, cwd, name, trashed_at FROM trash ORDER BY trashed_at DESC"
            )
            return [HistoryEntry(*row) for row in rows]

    def add(self, entries: list[HistoryEntry]) -> None:
        if not entries:
            return
        self.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        try:
            os.close(os.open(self.path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600))
        except FileExistsError:
            pass
        with closing(sqlite3.connect(self.path)) as db, db:
            db.execute("""
                CREATE TABLE IF NOT EXISTS trash (
                    agent TEXT NOT NULL, ref TEXT NOT NULL, session_id TEXT NOT NULL,
                    cwd TEXT NOT NULL, name TEXT NOT NULL, trashed_at REAL NOT NULL,
                    PRIMARY KEY (agent, session_id)
                )
            """)
            now = time.time()
            db.executemany(
                "INSERT OR IGNORE INTO trash VALUES (?, ?, ?, ?, ?, ?)",
                [(e.agent, e.ref, e.session_id, e.cwd, e.name, now) for e in entries],
            )

    def restore(self, identities: list[tuple[str, str]]) -> None:
        if not identities or not self.path.is_file():
            return
        with closing(sqlite3.connect(self.path.resolve().as_uri() + "?mode=rw", uri=True)) as db, db:
            db.executemany("DELETE FROM trash WHERE agent = ? AND session_id = ?", identities)
