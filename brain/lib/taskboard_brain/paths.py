"""Path resolution for TaskBoard's local-first Brain home and SQLite store."""

from __future__ import annotations

import os
from pathlib import Path


def brain_home() -> Path:
    raw = os.environ.get("TASKBOARD_HOME", "").strip()
    if raw:
        return Path(raw).expanduser().resolve()
    return (Path.home() / ".taskboard").resolve()


def taskos_support_dir() -> Path:
    override = os.environ.get("TASKOS_STORE_PATH", "").strip()
    if override:
        return Path(override).expanduser().resolve().parent
    return Path.home() / "Library" / "Application Support" / "TaskOS"


def tasks_db_path() -> Path:
    override = os.environ.get("TASKOS_STORE_PATH", "").strip()
    if override:
        return Path(override).expanduser().resolve()
    return taskos_support_dir() / "tasks.sqlite3"


def taskos_agents_path() -> Path:
    override = os.environ.get("TASKOS_AGENTS_PATH", "").strip()
    if override:
        return Path(override).expanduser().resolve()
    return Path.home() / ".config" / "taskos" / "agents.json"


def config_dir() -> Path:
    return brain_home() / "config"


def memory_dir() -> Path:
    return brain_home() / "memory"


def agents_dir() -> Path:
    return brain_home() / "agents"


def sessions_dir() -> Path:
    return brain_home() / "sessions"


def state_dir() -> Path:
    return brain_home() / "state"


def inbox_dir() -> Path:
    return brain_home() / "inbox"


def outbox_dir() -> Path:
    return brain_home() / "outbox"


def approvals_dir() -> Path:
    return brain_home() / "approvals" / "pending"


def logs_dir() -> Path:
    return brain_home() / "logs"


def ensure_layout() -> None:
    for d in (
        brain_home(),
        config_dir(),
        memory_dir(),
        agents_dir(),
        sessions_dir(),
        state_dir(),
        inbox_dir(),
        outbox_dir(),
        approvals_dir(),
        logs_dir(),
        taskos_support_dir(),
        taskos_agents_path().parent,
    ):
        try:
            d.mkdir(parents=True, exist_ok=True)
        except OSError:
            pass
