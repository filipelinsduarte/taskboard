"""Local activity reconciler matching recent sent Gmail messages against open TaskBoard cards."""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path
from typing import Any

from . import config, paths, tasks_db


def _extract_emails(text: str) -> set[str]:
    return {m.lower() for m in re.findall(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}", text or "")}


def reconcile() -> dict[str, Any]:
    sent_path = paths.taskos_support_dir() / "recent-gmail-sent.json"
    if not sent_path.exists():
        return {"ok": True, "updated": 0, "reason": "no sent snapshot yet"}

    snap = config.read_json(sent_path, {})
    messages = snap.get("messages") if isinstance(snap, dict) else []
    if not isinstance(messages, list) or not messages:
        return {"ok": True, "updated": 0}

    sent_threads: dict[str, dict[str, Any]] = {}
    for m in messages:
        tid = str(m.get("threadId") or "").strip()
        if tid and tid not in sent_threads:
            sent_threads[tid] = m

    open_tasks = tasks_db.list_tasks(status="needs_me", limit=200) + tasks_db.list_tasks(status="agent_review", limit=200)
    updated = 0
    for task in open_tasks:
        haystack = "\n".join([
            task.get("source_url") or "",
            task.get("notes") or "",
            task.get("proposed_action") or "",
        ])
        matched_msg = None
        for tid, msg in sent_threads.items():
            if tid and tid in haystack:
                matched_msg = msg
                break
        if matched_msg:
            sent_date = str(matched_msg.get("date") or "")
            if sent_date and sent_date > (task.get("updated_at") or ""):
                tasks_db.update_task(
                    task["id"],
                    status="waiting",
                    comment=f"Auto-reconciled: reply detected in Gmail thread {matched_msg.get('threadId')}.",
                    agent="Activity Reconciler",
                )
                updated += 1

    return {"ok": True, "checked": len(open_tasks), "updated": updated}


def main() -> int:
    sys.stdout.write(json.dumps(reconcile(), ensure_ascii=False) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
