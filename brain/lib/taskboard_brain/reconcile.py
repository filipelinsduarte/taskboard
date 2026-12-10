"""Local activity reconciler matching recent sent Gmail & Outlook messages against open TaskBoard cards."""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path
from typing import Any

from . import config, paths, tasks_db


def _extract_emails(text: str) -> set[str]:
    return {m.lower() for m in re.findall(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}", text or "")}


def _load_sent_messages() -> list[dict[str, Any]]:
    messages: list[dict[str, Any]] = []
    for fname in ("recent-gmail-sent.json", "recent-outlook-sent.json"):
        fp = paths.taskos_support_dir() / fname
        if not fp.exists():
            continue
        snap = config.read_json(fp, {})
        rows = snap.get("messages") if isinstance(snap, dict) else []
        if isinstance(rows, list):
            for r in rows:
                if isinstance(r, dict):
                    messages.append(r)
    return messages


def _msg_thread_id(msg: dict[str, Any]) -> str:
    return str(msg.get("threadID") or msg.get("threadId") or msg.get("conversationId") or "").strip()


def _msg_date_iso(msg: dict[str, Any]) -> str:
    return str(msg.get("dateISO") or msg.get("date") or "").strip()


def reconcile() -> dict[str, Any]:
    messages = _load_sent_messages()
    if not messages:
        return {"ok": True, "checked": 0, "updated": 0, "reason": "no sent snapshot yet"}

    sent_threads: dict[str, dict[str, Any]] = {}
    sent_by_recipient: dict[str, list[dict[str, Any]]] = {}
    for m in messages:
        tid = _msg_thread_id(m)
        if tid:
            existing = sent_threads.get(tid)
            if not existing or _msg_date_iso(m) > _msg_date_iso(existing):
                sent_threads[tid] = m
        to_emails = _extract_emails(str(m.get("to") or ""))
        for addr in to_emails:
            sent_by_recipient.setdefault(addr, []).append(m)

    open_tasks = tasks_db.list_tasks(status="needs_me", limit=200) + tasks_db.list_tasks(status="agent_review", limit=200)
    updated = 0
    updated_ids: list[str] = []
    for task in open_tasks:
        haystack = "\n".join([
            task.get("source_url") or "",
            task.get("notes") or "",
            task.get("proposed_action") or "",
        ])
        matched_msg = None
        for tid, msg in sent_threads.items():
            if tid and len(tid) >= 8 and tid in haystack:
                matched_msg = msg
                break
        if matched_msg is None:
            # Fallback: match if the card's email draft recipient + subject base match a newer sent message
            draft = task.get("proposed_action") or ""
            to_m = re.search(r"(?im)^To:\s*(.+)$", draft)
            subj_m = re.search(r"(?im)^Subject:\s*(.+)$", draft)
            if to_m and subj_m:
                draft_addrs = _extract_emails(to_m.group(1))
                draft_subj = re.sub(r"(?i)^(?:re|fwd?):\s*", "", subj_m.group(1).strip()).lower()
                if draft_addrs and len(draft_subj) >= 6:
                    for addr in draft_addrs:
                        for cand in sent_by_recipient.get(addr, []):
                            cand_subj = re.sub(r"(?i)^(?:re|fwd?):\s*", "", str(cand.get("subject") or "").strip()).lower()
                            if cand_subj and (draft_subj in cand_subj or cand_subj in draft_subj):
                                matched_msg = cand
                                break
                        if matched_msg:
                            break
        if matched_msg:
            sent_date = _msg_date_iso(matched_msg)
            if sent_date and sent_date > (task.get("updated_at") or ""):
                tid_label = _msg_thread_id(matched_msg) or "thread"
                tasks_db.update_task(
                    task["id"],
                    status="waiting",
                    comment=f"Auto-reconciled: reply detected in sent mail ({tid_label}).",
                    agent="Activity Reconciler",
                )
                updated += 1
                updated_ids.append(task["id"])

    return {"ok": True, "checked": len(open_tasks), "updated": updated, "updated_ids": updated_ids}


def main() -> int:
    res = reconcile()
    if res.get("updated", 0) > 0:
        sys.stdout.write(f"UPDATED: {res['updated']} task(s) reconciled\n")
    sys.stdout.write(json.dumps(res, ensure_ascii=False) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
