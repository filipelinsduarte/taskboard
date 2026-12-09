"""Live sessions, Agent review items, deliverables, decisions, and local file/clipboard actions."""

from __future__ import annotations

import json
import os
import time
import uuid
from pathlib import Path
from typing import Any

from . import agents, config, paths, tasks_db


def live_state_file() -> Path:
    return paths.state_dir() / "live-sessions.json"


def decisions_log_file() -> Path:
    return paths.state_dir() / "decisions.jsonl"


def _default_live() -> dict[str, Any]:
    return {
        "active": [],
        "recent": [],
        "review_ready": [],
        "deliverables_by_page": {},
        "agent_signals": {},
        "macbook_actions": [],
    }


def _norm_id(raw: str | None) -> str:
    return (raw or "").strip().lower()


def load_live() -> dict[str, Any]:
    st = config.read_json(live_state_file(), _default_live())
    if not isinstance(st, dict):
        st = _default_live()
    for k, v in _default_live().items():
        st.setdefault(k, v if not isinstance(v, (list, dict)) else type(v)())
    return st


def save_live(st: dict[str, Any]) -> None:
    config.atomic_write_json(live_state_file(), st)


def snapshot() -> dict[str, Any]:
    st = load_live()
    return {
        "ok": True,
        "ts": config.now_iso(),
        "active": st["active"],
        "recent": st["recent"][:40],
        "review_ready": st["review_ready"],
        "deliverables_by_page": st["deliverables_by_page"],
        "agent_signals": st["agent_signals"],
        "macbook_actions": [a for a in st["macbook_actions"] if a.get("status") in (None, "pending")],
    }


def start_session(
    page_id: str,
    title: str,
    *,
    agent_name: str = "Chief of Staff",
    engine: str = "local",
    model: str = "",
    activity: str = "Starting work on this task",
    pillar: str = "general",
    proactive: bool = False,
) -> dict[str, Any]:
    st = load_live()
    now = config.now_iso()
    sid = f"s-{time.strftime('%Y%m%d-%H%M%S', time.gmtime())}-{uuid.uuid4().hex[:6]}"
    norm_page = _norm_id(page_id)
    session = {
        "sid": sid,
        "page_id": norm_page,
        "title": title.strip() or "Untitled task",
        "status": "running",
        "result_status": None,
        "agent_name": agent_name,
        "engine": engine,
        "model": model,
        "engine_display": f"{engine}" + (f" ({model})" if model else ""),
        "pillar": pillar,
        "proactive": proactive,
        "started": now,
        "finished": "",
        "elapsed_s": 0,
        "current_activity": activity,
        "recent_steps": [{"ts": now, "phase": "start", "label": activity}],
        "error": "",
    }
    st["active"] = [s for s in st["active"] if _norm_id(s.get("page_id")) != norm_page]
    st["active"].insert(0, session)
    save_live(st)
    try:
        if tasks_db.get_task(page_id):
            tasks_db.update_task(page_id, status="in_progress")
    except Exception:
        pass
    return session


def step_session(sid: str, label: str, phase: str = "work") -> dict[str, Any] | None:
    st = load_live()
    now = config.now_iso()
    for s in st["active"]:
        if s.get("sid") == sid:
            s["current_activity"] = label.strip()
            steps = s.setdefault("recent_steps", [])
            steps.append({"ts": now, "phase": phase, "label": label.strip()})
            s["recent_steps"] = steps[-20:]
            save_live(st)
            return s
    return None


def finish_session(
    sid: str,
    *,
    status: str = "done",
    summary_points: list[str] | None = None,
    has_draft: bool = False,
    move_to_review: bool = True,
    error: str = "",
) -> dict[str, Any] | None:
    st = load_live()
    now = config.now_iso()
    found = None
    remaining = []
    for s in st["active"]:
        if s.get("sid") == sid:
            found = s
        else:
            remaining.append(s)
    if found is None:
        return None
    st["active"] = remaining
    found["status"] = "failed" if error else "done"
    found["result_status"] = status
    found["finished"] = now
    found["error"] = error.strip()
    if summary_points:
        found["current_activity"] = summary_points[0]
    st["recent"].insert(0, found)
    st["recent"] = st["recent"][:40]

    page_id = _norm_id(found.get("page_id"))
    if move_to_review and not error and page_id:
        review_item = {
            "page_id": page_id,
            "title": found.get("title", ""),
            "agent": found.get("agent_name", "Chief of Staff"),
            "pillar": found.get("pillar", "general"),
            "proactive": bool(found.get("proactive", False)),
            "has_draft": bool(has_draft),
            "engine_display": found.get("engine_display", ""),
            "summary_points": summary_points or ["Work finished and ready for review"],
            "url": "",
            "sid": sid,
            "completed_at": now,
            "completed_ts": time.time(),
        }
        st["review_ready"] = [r for r in st["review_ready"] if _norm_id(r.get("page_id")) != page_id]
        st["review_ready"].insert(0, review_item)
        try:
            if tasks_db.get_task(page_id):
                tasks_db.update_task(page_id, status="agent_review")
        except Exception:
            pass

    save_live(st)
    return found


def add_deliverable(
    page_id: str,
    *,
    title: str,
    kind: str = "research_report",
    rel_path: str = "",
    url: str | None = None,
    port: int | None = None,
    repo: str | None = None,
    branch: str | None = None,
    sid: str = "",
) -> dict[str, Any]:
    st = load_live()
    norm_page = _norm_id(page_id)
    now = config.now_iso()
    size = 0
    if rel_path:
        p = Path(rel_path).expanduser()
        if p.exists() and p.is_file():
            size = p.stat().st_size
    item = {
        "sid": sid or f"s-{uuid.uuid4().hex[:8]}",
        "page_id": norm_page,
        "rel_path": rel_path,
        "bundle_dir": "",
        "title": title.strip(),
        "kind": kind.strip() or "document",
        "bytes": size,
        "updated": now,
        "url": url,
        "host": "localhost" if port else None,
        "port": port,
        "route": "/" if port else None,
        "repo": repo,
        "branch": branch,
        "worktree": None,
        "live": True if port else None,
    }
    bucket = st["deliverables_by_page"].setdefault(norm_page, [])
    # Latest version only: replace an earlier deliverable with the same title or kind+url
    bucket = [d for d in bucket if not (d.get("title") == item["title"] or (url and d.get("url") == url))]
    bucket.insert(0, item)
    st["deliverables_by_page"][norm_page] = bucket[:20]
    save_live(st)
    return item


def clear_review(page_id: str, reason: str = "reviewed", discard_reason: str | None = None) -> dict[str, Any]:
    st = load_live()
    norm_page = _norm_id(page_id)
    st["review_ready"] = [r for r in st["review_ready"] if _norm_id(r.get("page_id")) != norm_page]
    save_live(st)
    return {"ok": True, "page_id": norm_page, "reason": reason, "discard_reason": discard_reason}


def retry_session(target_id: str) -> dict[str, Any]:
    st = load_live()
    norm = _norm_id(target_id)
    for s in st["active"]:
        if _norm_id(s.get("sid")) == norm or _norm_id(s.get("page_id")) == norm:
            return {"ok": True, "already_active": True, "engine": s.get("engine", "local"), "status": s.get("status", "running")}
    task = tasks_db.get_task(target_id)
    title = task["title"] if task else f"Retry {target_id}"
    routed = agents.route_text(title)
    session = start_session(
        page_id=task["page_id"] if task else target_id,
        title=title,
        agent_name=routed["agent"]["name"],
        engine=routed["engine"],
        activity="Queued for retry",
    )
    return {"ok": True, "already_active": False, "sid": session["sid"], "engine": routed["engine"], "status": "queued"}


def deliver_decision(payload: dict[str, Any]) -> dict[str, Any]:
    """Receive an approval, revision request, or question answer from TaskBoard's durable outbox."""
    paths.ensure_layout()
    entry = dict(payload)
    entry["received_at"] = config.now_iso()
    with decisions_log_file().open("a", encoding="utf-8") as fh:
        fh.write(json.dumps(entry, ensure_ascii=False) + "\n")

    page_id = str(payload.get("page_id") or "").strip()
    decision = str(payload.get("decision_cli") or payload.get("decision") or "").strip().lower()
    agent_name = str(payload.get("agent") or "Chief of Staff").strip()
    answer = str(payload.get("answer") or "").strip()
    text = str(payload.get("text") or "").strip()
    title = str(payload.get("title") or "").strip()

    if page_id and tasks_db.get_task(page_id):
        if decision in ("discard", "discarded"):
            tasks_db.update_task(page_id, status="archived", comment="Discarded from TaskBoard.", agent="User")
            clear_review(page_id, reason="discarded")
        elif decision in ("sent",):
            tasks_db.update_task(page_id, status="waiting", comment="Marked sent from TaskBoard.", agent="User")
            clear_review(page_id, reason="sent")
        elif decision in ("revise", "answer", "answered", "send"):
            receipt = f"Got it. {agent_name} received your decision"
            if answer:
                receipt = f"Got it, you picked: {answer}. {agent_name} is on it."
            elif text:
                receipt = f"Got it. {agent_name} received your note: {text[:180]}"
            tasks_db.update_task(page_id, comment=receipt, agent=agent_name)
            start_session(
                page_id=page_id,
                title=title or page_id,
                agent_name=agent_name,
                engine="local",
                activity=receipt,
            )

    return {"ok": True, "received_at": entry["received_at"], "page_id": page_id, "decision": decision}


def enqueue_local_action(
    kind: str,
    *,
    path: str | None = None,
    text: str | None = None,
    url: str | None = None,
    label: str | None = None,
    page_id: str | None = None,
    reveal: bool = False,
    open_after: bool = False,
) -> dict[str, Any]:
    st = load_live()
    size = None
    filename = None
    if path:
        p = Path(path).expanduser()
        filename = p.name
        if p.exists() and p.is_file():
            size = p.stat().st_size
    action = {
        "id": f"act-{uuid.uuid4().hex[:8]}",
        "kind": kind,
        "status": "pending",
        "page_id": page_id,
        "remote_path": str(Path(path).expanduser()) if path else None,
        "filename": filename,
        "bytes": size,
        "open_after": open_after,
        "reveal": reveal,
        "text": text,
        "url": url,
        "label": label,
    }
    st["macbook_actions"].append(action)
    save_live(st)
    return action


def ack_local_action(action_id: str, status: str = "done", dest: str | None = None, error: str | None = None) -> dict[str, Any]:
    st = load_live()
    for a in st["macbook_actions"]:
        if a.get("id") == action_id:
            a["status"] = status
            if dest:
                a["dest"] = dest
            if error:
                a["error"] = error
            break
    save_live(st)
    return {"ok": True, "id": action_id, "status": status}
