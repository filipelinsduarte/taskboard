"""Direct SQLite reader/writer matching TaskBoard's Shared/TaskStore.swift schema (user_version 9)."""

from __future__ import annotations

import json
import sqlite3
import uuid
from pathlib import Path
from typing import Any

from . import config, paths

VALID_STATUSES = {
    "needs_me",
    "in_progress",
    "agent_review",
    "waiting",
    "scheduled",
    "backlog",
    "done",
    "archived",
}

STATUS_ALIASES = {
    "needs me": "needs_me",
    "needs_me": "needs_me",
    "todo": "needs_me",
    "to do": "needs_me",
    "in progress": "in_progress",
    "in_progress": "in_progress",
    "working": "in_progress",
    "agents working": "in_progress",
    "agent review": "agent_review",
    "agent_review": "agent_review",
    "review": "agent_review",
    "waiting": "waiting",
    "waiting on others": "waiting",
    "scheduled": "scheduled",
    "backlog": "backlog",
    "done": "done",
    "completed": "done",
    "archived": "archived",
    "discard": "archived",
    "discarded": "archived",
}

VALID_KINDS = {"task", "follow_up", "reminder", "alert"}
VALID_PRIORITIES = {"urgent", "high", "medium", "low"}

SCHEMA_SQL = """
CREATE TABLE IF NOT EXISTS store_state(key TEXT PRIMARY KEY, value TEXT NOT NULL);
INSERT OR IGNORE INTO store_state VALUES ('revision', '0');
CREATE TABLE IF NOT EXISTS tasks(
    id TEXT PRIMARY KEY, title TEXT NOT NULL, notes TEXT, proposed_action TEXT,
    status TEXT NOT NULL CHECK(status IN ('needs_me','in_progress','agent_review','waiting','scheduled','backlog','done','archived')),
    origin TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('task','follow_up','reminder','alert')),
    client TEXT, person TEXT, due TEXT, priority TEXT, source_url TEXT,
    created_at TEXT NOT NULL, updated_at TEXT NOT NULL, completed_at TEXT, revision INTEGER NOT NULL,
    activation_revision INTEGER, approved_at TEXT, notion_page_id TEXT UNIQUE, notion_page_url TEXT, notion_data_source_id TEXT, import_id TEXT,
    remote_status TEXT, remote_version TEXT, dedupe_key TEXT UNIQUE, legacy_source TEXT,
    session_tool TEXT, session_id TEXT, sent_at TEXT, gmail_message_id TEXT,
    CHECK((session_tool IS NULL) = (session_id IS NULL))
);
CREATE TABLE IF NOT EXISTS sessions(
    tool TEXT NOT NULL, session_id TEXT NOT NULL, cwd TEXT, tty TEXT, host_bundle_id TEXT,
    agent_pid INTEGER, agent_started_at TEXT, lifecycle_state TEXT NOT NULL, current_turn TEXT,
    last_event_time TEXT NOT NULL, context_task_id TEXT REFERENCES tasks(id) ON DELETE SET NULL,
    PRIMARY KEY(tool, session_id)
);
CREATE TABLE IF NOT EXISTS processed_events(
    scope TEXT NOT NULL, id TEXT NOT NULL, fingerprint TEXT NOT NULL,
    result TEXT NOT NULL, PRIMARY KEY(scope, id)
);
CREATE TABLE IF NOT EXISTS sync_state(key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS notion_outbox(
    page_id TEXT PRIMARY KEY, task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
    revision INTEGER NOT NULL, status TEXT NOT NULL, edited_at TEXT NOT NULL,
    remote_status TEXT, remote_version TEXT, attempted INTEGER NOT NULL DEFAULT 0, approval_at TEXT, comment_text TEXT
);
CREATE TABLE IF NOT EXISTS notion_approval_comments(
    page_id TEXT NOT NULL, revision INTEGER NOT NULL, approval_at TEXT NOT NULL, comment_text TEXT,
    PRIMARY KEY(page_id, revision)
);
CREATE TABLE IF NOT EXISTS notification_receipts(
    id TEXT PRIMARY KEY, task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
    delivered_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS email_send_receipts(
    task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
    revision INTEGER NOT NULL, body_hash TEXT NOT NULL, reserved_at REAL NOT NULL,
    lease TEXT NOT NULL, sent_at REAL, result_revision INTEGER,
    PRIMARY KEY(task_id, revision, body_hash)
);
CREATE INDEX IF NOT EXISTS tasks_status_due ON tasks(status, due);
CREATE INDEX IF NOT EXISTS tasks_origin_client ON tasks(origin, client);
CREATE INDEX IF NOT EXISTS tasks_session ON tasks(session_tool, session_id);
CREATE INDEX IF NOT EXISTS tasks_import ON tasks(notion_data_source_id, import_id);
"""


def normalize_status(raw: str | None) -> str:
    if not raw:
        return "needs_me"
    return STATUS_ALIASES.get(raw.strip().lower(), "needs_me")


def _connect(db_path: Path | None = None) -> sqlite3.Connection:
    target = db_path or paths.tasks_db_path()
    target.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(target), timeout=5.0)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA busy_timeout = 5000")
    conn.execute("PRAGMA journal_mode = WAL")
    return conn


def ensure_schema(db_path: Path | None = None) -> Path:
    target = db_path or paths.tasks_db_path()
    with _connect(target) as conn:
        uv = conn.execute("PRAGMA user_version").fetchone()[0]
        if uv == 0:
            conn.executescript(SCHEMA_SQL)
            conn.execute("PRAGMA user_version = 9")
            conn.commit()
    return target


def _bump_revision(conn: sqlite3.Connection) -> None:
    row = conn.execute("SELECT value FROM store_state WHERE key = 'revision'").fetchone()
    cur = int(row["value"]) if row else 0
    conn.execute(
        "INSERT INTO store_state(key, value) VALUES ('revision', ?) "
        "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
        (str(cur + 1),),
    )


def _row_to_dict(row: sqlite3.Row) -> dict[str, Any]:
    return {
        "id": row["id"],
        "page_id": row["notion_page_id"] or row["id"],
        "title": row["title"],
        "status": row["status"],
        "origin": row["origin"],
        "kind": row["kind"],
        "client": row["client"],
        "person": row["person"],
        "due": row["due"],
        "priority": row["priority"],
        "source_url": row["source_url"],
        "notes": row["notes"] or "",
        "proposed_action": row["proposed_action"] or "",
        "created_at": row["created_at"],
        "updated_at": row["updated_at"],
        "completed_at": row["completed_at"],
        "revision": row["revision"],
    }


def list_tasks(
    status: str | None = None,
    client: str | None = None,
    query: str | None = None,
    limit: int = 100,
    include_archived: bool = False,
    db_path: Path | None = None,
) -> list[dict[str, Any]]:
    ensure_schema(db_path)
    clauses: list[str] = []
    params: list[Any] = []
    if status:
        clauses.append("status = ?")
        params.append(normalize_status(status))
    elif not include_archived:
        clauses.append("status NOT IN ('done', 'archived')")
    if client:
        clauses.append("LOWER(COALESCE(client, '')) LIKE ?")
        params.append(f"%{client.strip().lower()}%")
    if query:
        q = f"%{query.strip().lower()}%"
        clauses.append("(LOWER(title) LIKE ? OR LOWER(COALESCE(notes, '')) LIKE ? OR LOWER(COALESCE(proposed_action, '')) LIKE ?)")
        params.extend([q, q, q])
    where = f"WHERE {' AND '.join(clauses)}" if clauses else ""
    sql = f"SELECT * FROM tasks {where} ORDER BY updated_at DESC LIMIT ?"
    params.append(max(1, min(limit, 500)))
    with _connect(db_path) as conn:
        rows = conn.execute(sql, params).fetchall()
    return [_row_to_dict(r) for r in rows]


def get_task(task_or_page_id: str, db_path: Path | None = None) -> dict[str, Any] | None:
    ensure_schema(db_path)
    needle = task_or_page_id.strip()
    compact = needle.replace("-", "").lower()
    with _connect(db_path) as conn:
        row = conn.execute(
            "SELECT * FROM tasks WHERE id = ? OR LOWER(COALESCE(notion_page_id, '')) = LOWER(?) "
            "OR REPLACE(LOWER(COALESCE(notion_page_id, '')), '-', '') = ?",
            (needle, needle, compact),
        ).fetchone()
        if not row:
            row = conn.execute(
                "SELECT * FROM tasks WHERE LOWER(id) LIKE ? OR LOWER(COALESCE(notion_page_id, '')) LIKE ? LIMIT 1",
                (f"{needle.lower()}%", f"{needle.lower()}%"),
            ).fetchone()
    return _row_to_dict(row) if row else None


def create_task(
    title: str,
    *,
    status: str = "needs_me",
    origin: str = "agent",
    kind: str = "task",
    notes: str = "",
    proposed_action: str = "",
    client: str | None = None,
    person: str | None = None,
    due: str | None = None,
    priority: str | None = None,
    source_url: str | None = None,
    agent: str | None = None,
    db_path: Path | None = None,
) -> dict[str, Any]:
    ensure_schema(db_path)
    clean_title = title.strip()
    if not clean_title:
        raise ValueError("title cannot be empty")
    st = normalize_status(status)
    kd = kind if kind in VALID_KINDS else "task"
    prio = priority.lower() if priority and priority.lower() in VALID_PRIORITIES else None
    ts = config.now_iso()
    tid = str(uuid.uuid4()).lower()
    full_proposed = proposed_action.strip()
    if agent and full_proposed and "Assigned to:" not in full_proposed:
        full_proposed = f"Assigned to: {agent} via TaskBoard\n\n{full_proposed}"
    elif agent and not full_proposed:
        full_proposed = f"Assigned to: {agent} via TaskBoard"

    with _connect(db_path) as conn:
        conn.execute(
            """
            INSERT INTO tasks (
                id, title, notes, proposed_action, status, origin, kind,
                client, person, due, priority, source_url,
                created_at, updated_at, completed_at, revision
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)
            """,
            (
                tid,
                clean_title,
                notes.strip() or None,
                full_proposed or None,
                st,
                origin.strip() or "agent",
                kd,
                client.strip() if client else None,
                person.strip() if person else None,
                due.strip() if due else None,
                prio,
                source_url.strip() if source_url else None,
                ts,
                ts,
                ts if st == "done" else None,
            ),
        )
        _bump_revision(conn)
        conn.commit()
    return get_task(tid, db_path=db_path) or {"id": tid, "title": clean_title, "status": st}


def update_task(
    task_or_page_id: str,
    *,
    title: str | None = None,
    status: str | None = None,
    notes: str | None = None,
    append_note: str | None = None,
    proposed_action: str | None = None,
    comment: str | None = None,
    agent: str | None = None,
    client: str | None = None,
    priority: str | None = None,
    due: str | None = None,
    db_path: Path | None = None,
) -> dict[str, Any]:
    existing = get_task(task_or_page_id, db_path=db_path)
    if not existing:
        raise KeyError(f"Task not found: {task_or_page_id}")
    tid = existing["id"]
    new_title = title.strip() if title else existing["title"]
    new_status = normalize_status(status) if status else existing["status"]
    new_notes = notes if notes is not None else existing["notes"]
    if append_note:
        stamp = config.now_iso()
        prefix = f"[{stamp}] " + (f"{agent}: " if agent else "")
        new_notes = (new_notes.rstrip() + "\n\n" + prefix + append_note.strip()).strip()
    if comment:
        stamp = config.now_iso()
        who = agent or "Agent"
        block = f"\n\n---\n**{who}** ({stamp}):\n{comment.strip()}"
        new_notes = (new_notes.rstrip() + block).strip()
    new_proposed = proposed_action if proposed_action is not None else existing["proposed_action"]
    new_client = client if client is not None else existing["client"]
    new_priority = priority.lower() if priority and priority.lower() in VALID_PRIORITIES else existing["priority"]
    new_due = due if due is not None else existing["due"]
    ts = config.now_iso()
    completed_at = ts if new_status == "done" else (None if new_status not in ("done", "archived") else existing["completed_at"])

    with _connect(db_path) as conn:
        conn.execute(
            """
            UPDATE tasks
               SET title = ?, status = ?, notes = ?, proposed_action = ?,
                   client = ?, priority = ?, due = ?,
                   updated_at = ?, completed_at = ?, revision = revision + 1
             WHERE id = ?
            """,
            (
                new_title,
                new_status,
                new_notes or None,
                new_proposed or None,
                new_client,
                new_priority,
                new_due,
                ts,
                completed_at,
                tid,
            ),
        )
        _bump_revision(conn)
        conn.commit()
    return get_task(tid, db_path=db_path) or existing
