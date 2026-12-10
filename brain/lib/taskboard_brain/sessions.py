"""Live sessions, Agent review items, deliverables, decisions, and local file/clipboard actions."""

from __future__ import annotations

import fcntl
import json
import os
import time
import uuid
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterator

from . import agents, config, paths, tasks_db


def live_state_file() -> Path:
    return paths.state_dir() / "live-sessions.json"


def live_lock_file() -> Path:
    return paths.state_dir() / "live-sessions.lock"


def decisions_log_file() -> Path:
    return paths.state_dir() / "decisions.jsonl"


def decisions_state_file() -> Path:
    return paths.state_dir() / "decisions-state.json"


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


def _iso_to_ts(raw: str | None) -> float:
    if not raw:
        return 0.0
    try:
        s = raw.strip().replace("Z", "+00:00")
        return datetime.fromisoformat(s).timestamp()
    except Exception:
        return 0.0


def _pid_alive(pid: int | None) -> bool:
    if not pid or pid <= 0:
        return False
    try:
        os.kill(int(pid), 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False


@contextmanager
def _live_lock() -> Iterator[None]:
    paths.ensure_layout()
    lf = live_lock_file()
    with lf.open("w", encoding="utf-8") as fh:
        fcntl.flock(fh, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(fh, fcntl.LOCK_UN)


def load_live() -> dict[str, Any]:
    st = config.read_json(live_state_file(), _default_live())
    if not isinstance(st, dict):
        st = _default_live()
    for k, v in _default_live().items():
        st.setdefault(k, v if not isinstance(v, (list, dict)) else type(v)())
    return st


def save_live(st: dict[str, Any]) -> None:
    config.atomic_write_json(live_state_file(), st)


def reap_stale_sessions(max_age_seconds: int = 1800) -> int:
    """Move dead or timed-out active sessions out of `active` so cards never get stuck."""
    now_ts = time.time()
    now_str = config.now_iso()
    reaped = 0
    with _live_lock():
        st = load_live()
        kept: list[dict[str, Any]] = []
        for s in st["active"]:
            pid = s.get("pid")
            started_ts = _iso_to_ts(s.get("started"))
            age = max(0.0, now_ts - started_ts) if started_ts else 0.0
            is_dead_pid = isinstance(pid, int) and pid > 0 and not _pid_alive(pid)
            is_expired = age > max_age_seconds
            if is_dead_pid or is_expired:
                s = dict(s)
                s["status"] = "failed"
                s["result_status"] = "stale_reaped"
                s["finished"] = now_str
                s["elapsed_s"] = int(age)
                s["error"] = "Worker process exited unexpectedly" if is_dead_pid else f"Session exceeded {max_age_seconds}s"
                st["recent"].insert(0, s)
                reaped += 1
            else:
                if started_ts:
                    s["elapsed_s"] = int(age)
                kept.append(s)
        if reaped > 0:
            st["active"] = kept
            st["recent"] = st["recent"][:40]
            save_live(st)
    return reaped


def prune_closed_reviews() -> int:
    """Remove cards from `review_ready` if their SQLite task was moved to done/archived/waiting."""
    pruned = 0
    with _live_lock():
        st = load_live()
        kept: list[dict[str, Any]] = []
        for item in st["review_ready"]:
            pid = _norm_id(item.get("page_id"))
            task = tasks_db.get_task(pid) if pid else None
            if task and task.get("status") in ("done", "archived", "waiting"):
                pruned += 1
                continue
            kept.append(item)
        if pruned > 0:
            st["review_ready"] = kept
            save_live(st)
    return pruned


def snapshot() -> dict[str, Any]:
    reap_stale_sessions()
    st = load_live()
    now_ts = time.time()
    active_out = []
    for s in st["active"]:
        row = dict(s)
        started_ts = _iso_to_ts(row.get("started"))
        if started_ts:
            row["elapsed_s"] = max(0, int(now_ts - started_ts))
        active_out.append(row)
    return {
        "ok": True,
        "ts": config.now_iso(),
        "active": active_out,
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
    pid: int | None = None,
    sid: str | None = None,
) -> dict[str, Any]:
    now = config.now_iso()
    session_id = sid or f"s-{time.strftime('%Y%m%d-%H%M%S', time.gmtime())}-{uuid.uuid4().hex[:6]}"
    norm_page = _norm_id(page_id)
    session = {
        "sid": session_id,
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
        "pid": pid,
    }
    with _live_lock():
        st = load_live()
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
    now = config.now_iso()
    now_ts = time.time()
    with _live_lock():
        st = load_live()
        for s in st["active"]:
            if s.get("sid") == sid:
                s["current_activity"] = label.strip()
                started_ts = _iso_to_ts(s.get("started"))
                if started_ts:
                    s["elapsed_s"] = max(0, int(now_ts - started_ts))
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
    now = config.now_iso()
    now_ts = time.time()
    found = None
    page_id = ""
    with _live_lock():
        st = load_live()
        remaining = []
        for s in st["active"]:
            if s.get("sid") == sid:
                found = s
            else:
                remaining.append(s)
        if found is None:
            return None
        st["active"] = remaining
        started_ts = _iso_to_ts(found.get("started"))
        found["status"] = "failed" if error else "done"
        found["result_status"] = status
        found["finished"] = now
        found["elapsed_s"] = max(0, int(now_ts - started_ts)) if started_ts else 0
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
                "completed_ts": now_ts,
            }
            st["review_ready"] = [r for r in st["review_ready"] if _norm_id(r.get("page_id")) != page_id]
            st["review_ready"].insert(0, review_item)
        save_live(st)

    if move_to_review and not error and page_id:
        try:
            if tasks_db.get_task(page_id):
                tasks_db.update_task(page_id, status="agent_review")
        except Exception:
            pass

    return found


def add_deliverable(
    page_id: str,
    *,
    title: str,
    kind: str = "research_report",
    rel_path: str = "",
    bundle_dir: str = "",
    url: str | None = None,
    port: int | None = None,
    repo: str | None = None,
    branch: str | None = None,
    sid: str = "",
) -> dict[str, Any]:
    norm_page = _norm_id(page_id)
    now = config.now_iso()
    size = 0
    if rel_path:
        p = Path(rel_path).expanduser()
        if not p.is_absolute() and sid:
            p = paths.sessions_dir() / sid / rel_path
        if p.exists() and p.is_file():
            size = p.stat().st_size
    item = {
        "sid": sid or f"s-{uuid.uuid4().hex[:8]}",
        "page_id": norm_page,
        "rel_path": rel_path,
        "bundle_dir": bundle_dir,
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
    with _live_lock():
        st = load_live()
        bucket = st["deliverables_by_page"].setdefault(norm_page, [])
        # Latest version only: replace an earlier deliverable with the same title or kind+url
        bucket = [d for d in bucket if not (d.get("title") == item["title"] or (url and d.get("url") == url))]
        bucket.insert(0, item)
        st["deliverables_by_page"][norm_page] = bucket[:20]
        save_live(st)
    return item


def discover_session_deliverables(sid: str, page_id: str) -> list[dict[str, Any]]:
    """Scan ~/.taskboard/sessions/<sid>/ for agent-created deliverables and register them."""
    sess_dir = paths.sessions_dir() / sid
    if not sess_dir.exists() or not sess_dir.is_dir():
        return []

    found: list[dict[str, Any]] = []
    skip_parts = {"node_modules", ".git", ".next", "__pycache__", "venv", ".venv"}
    for fp in sorted(sess_dir.rglob("*")):
        if not fp.is_file() or fp.is_symlink():
            continue
        rel = fp.relative_to(sess_dir)
        if any(part in skip_parts or part.startswith(".") for part in rel.parts):
            continue
        rel_str = rel.as_posix()
        ext = fp.suffix.lower()
        kind = ""
        bundle_dir = ""
        if ext in (".html", ".htm"):
            kind = "html_preview"
            bundle_dir = rel.parent.as_posix() if rel.parent != Path(".") else ""
        elif ext == ".md":
            kind = "research_report"
        elif ext == ".pdf":
            kind = "pdf"
        elif ext in (".mp4", ".mov", ".webm"):
            kind = "video"
        elif ext in (".zip", ".tgz", ".gz"):
            kind = "archive"
        else:
            continue

        stem = fp.stem.replace("-", " ").replace("_", " ").strip()
        if stem.lower() in ("index", "preview") and rel.parent != Path("."):
            stem = rel.parent.name.replace("-", " ").replace("_", " ").strip()
        title = stem.title() if stem else fp.name
        found.append(
            add_deliverable(
                page_id,
                title=title,
                kind=kind,
                rel_path=rel_str,
                bundle_dir=bundle_dir,
                sid=sid,
            )
        )
    return found


def clear_review(page_id: str, reason: str = "reviewed", discard_reason: str | None = None) -> dict[str, Any]:
    norm_page = _norm_id(page_id)
    with _live_lock():
        st = load_live()
        st["review_ready"] = [r for r in st["review_ready"] if _norm_id(r.get("page_id")) != norm_page]
        save_live(st)
    return {"ok": True, "page_id": norm_page, "reason": reason, "discard_reason": discard_reason}


def retry_session(target_id: str, *, spawn: bool = True) -> dict[str, Any]:
    reap_stale_sessions()
    st = load_live()
    norm = _norm_id(target_id)
    for s in st["active"]:
        if _norm_id(s.get("sid")) == norm or _norm_id(s.get("page_id")) == norm:
            return {"ok": True, "already_active": True, "engine": s.get("engine", "local"), "status": s.get("status", "running")}

    task = tasks_db.get_task(target_id)
    page_id = task["page_id"] if task else target_id
    title = task["title"] if task else f"Retry {target_id}"
    routed = agents.route_text(title)
    session = start_session(
        page_id=page_id,
        title=title,
        agent_name=routed["agent"]["name"],
        engine=routed["engine"],
        activity=f"Queued for retry via {routed['agent']['name']}",
    )
    spawned = False
    worker_pid = None
    if spawn and task and os.environ.get("TASKBOARD_NO_SPAWN") != "1":
        from . import worker

        spawn_res = worker.spawn_worker_for_task(
            task["id"],
            agent_name=routed["agent"]["name"],
            reason="retry",
            sid=session["sid"],
        )
        spawned = bool(spawn_res.get("ok"))
        worker_pid = spawn_res.get("pid")
    return {
        "ok": True,
        "already_active": False,
        "sid": session["sid"],
        "engine": routed["engine"],
        "status": "running" if spawned else "queued",
        "spawned": spawned,
        "pid": worker_pid,
    }


def _mark_decision_dispatched(decision_id: str, status: str = "dispatched") -> None:
    st = config.read_json(decisions_state_file(), {"handled": {}})
    if not isinstance(st, dict):
        st = {"handled": {}}
    handled = st.setdefault("handled", {})
    handled[decision_id] = {"status": status, "ts": config.now_iso()}
    # Keep recent 500 entries
    if len(handled) > 500:
        keys = list(handled.keys())[-400:]
        st["handled"] = {k: handled[k] for k in keys}
    config.atomic_write_json(decisions_state_file(), st)


def pending_decisions(limit: int = 10) -> list[dict[str, Any]]:
    """Return any revise/answer/send decisions that were logged but not yet dispatched to a worker."""
    if not decisions_log_file().exists():
        return []
    state = config.read_json(decisions_state_file(), {"handled": {}})
    handled = state.get("handled", {}) if isinstance(state, dict) else {}
    pending: list[dict[str, Any]] = []
    for line in decisions_log_file().read_text(encoding="utf-8", errors="replace").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            row = json.loads(line)
        except Exception:
            continue
        did = str(row.get("decision_id") or row.get("dedupe_key") or "")
        dec = str(row.get("decision_cli") or row.get("decision") or "").strip().lower()
        if not did or did in handled:
            continue
        if dec in ("revise", "answer", "answered", "send"):
            pending.append(row)
    return pending[-limit:]


def deliver_decision(payload: dict[str, Any], *, spawn: bool = True) -> dict[str, Any]:
    """Receive an approval, revision request, or question answer from TaskBoard's durable outbox."""
    paths.ensure_layout()
    entry = dict(payload)
    decision_id = str(payload.get("dedupe_key") or f"dec-{uuid.uuid4().hex[:10]}")
    entry["decision_id"] = decision_id
    entry["received_at"] = config.now_iso()
    with decisions_log_file().open("a", encoding="utf-8") as fh:
        fh.write(json.dumps(entry, ensure_ascii=False) + "\n")

    page_id = str(payload.get("page_id") or "").strip()
    decision = str(payload.get("decision_cli") or payload.get("decision") or "").strip().lower()
    agent_name = str(payload.get("agent") or "Chief of Staff").strip()
    answer = str(payload.get("answer") or "").strip()
    text = str(payload.get("text") or "").strip()
    title = str(payload.get("title") or "").strip()

    spawned = False
    worker_pid = None
    sid = None
    task = tasks_db.get_task(page_id) if page_id else None

    if task:
        if decision in ("discard", "discarded"):
            tasks_db.update_task(task["id"], status="archived", comment="Discarded from TaskBoard.", agent="User")
            clear_review(task["page_id"], reason="discarded")
            _mark_decision_dispatched(decision_id, "archived")
        elif decision in ("sent",):
            tasks_db.update_task(task["id"], status="waiting", comment="Marked sent from TaskBoard.", agent="User")
            clear_review(task["page_id"], reason="sent")
            _mark_decision_dispatched(decision_id, "sent")
        elif decision in ("revise", "answer", "answered", "send"):
            receipt = f"Got it. {agent_name} received your decision"
            if answer:
                receipt = f"Got it, you picked: {answer}. {agent_name} is on it."
            elif text:
                receipt = f"Got it. {agent_name} received your note: {text[:180]}"
            tasks_db.update_task(task["id"], comment=receipt, agent=agent_name)
            routed = agents.route_text(f"{title or task['title']}\n{text}\n{answer}")
            chosen_agent = agent_name if agent_name and agent_name.lower() not in ("taskboard brain", "brain") else routed["agent"]["name"]
            session = start_session(
                page_id=task["page_id"],
                title=title or task["title"],
                agent_name=chosen_agent,
                engine=routed["engine"],
                activity=receipt,
            )
            sid = session["sid"]
            if spawn and os.environ.get("TASKBOARD_NO_SPAWN") != "1":
                from . import worker

                feedback_note = answer or text or f"Human decision: {decision}"
                res = worker.spawn_worker_for_task(
                    task["id"],
                    agent_name=chosen_agent,
                    feedback=feedback_note,
                    reason=f"decision:{decision}",
                    sid=sid,
                )
                spawned = bool(res.get("ok"))
                worker_pid = res.get("pid")
                if spawned:
                    _mark_decision_dispatched(decision_id, f"spawned:{sid}")
        else:
            _mark_decision_dispatched(decision_id, f"ignored:{decision}")
    else:
        _mark_decision_dispatched(decision_id, "no_local_task")

    return {
        "ok": True,
        "decision_id": decision_id,
        "received_at": entry["received_at"],
        "page_id": page_id,
        "decision": decision,
        "sid": sid,
        "spawned": spawned,
        "pid": worker_pid,
    }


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
    with _live_lock():
        st = load_live()
        st["macbook_actions"].append(action)
        save_live(st)
    return action


def ack_local_action(action_id: str, status: str = "done", dest: str | None = None, error: str | None = None) -> dict[str, Any]:
    with _live_lock():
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
