"""Deterministic local Autopilot control plane (zero-LLM scheduler, WIP brake, cooldowns, Tier 0/1/2 dispatch)."""

from __future__ import annotations

import fcntl
import re
import time
from pathlib import Path
from typing import Any

from . import agents, config, connectors, paths, projects, reconcile, sessions, tasks_db, worker


def state_file() -> Path:
    return paths.state_dir() / "autopilot-state.json"


def lock_file() -> Path:
    return paths.state_dir() / "autopilot.lock"


def _default_state() -> dict[str, Any]:
    return {
        "day": config.today_iso(),
        "runs_today": 0,
        "proactive_today": 0,
        "paused": False,
        "last_tick_at": None,
        "last_summary": "",
        "task_cooldowns": {},
        "project_cooldowns": {},
    }


def load_state() -> dict[str, Any]:
    st = config.read_json(state_file(), _default_state())
    if not isinstance(st, dict):
        st = _default_state()
    for k, v in _default_state().items():
        st.setdefault(k, v if not isinstance(v, dict) else {})
    if st.get("day") != config.today_iso():
        st["day"] = config.today_iso()
        st["runs_today"] = 0
        st["proactive_today"] = 0
    return st


def save_state(st: dict[str, Any]) -> None:
    config.atomic_write_json(state_file(), st)


def _already_has_ready_draft(task: dict[str, Any]) -> bool:
    """Avoid re-running autopilot on cards that already contain a finished outbound draft."""
    pa = (task.get("proposed_action") or "").strip()
    if len(pa) < 60:
        return False
    # If proposed_action is only "Assigned to: ..." header, it's NOT a draft yet
    non_header_lines = [
        ln.strip()
        for ln in pa.splitlines()
        if ln.strip() and not ln.strip().lower().startswith("assigned to:")
    ]
    if not non_header_lines:
        return False
    joined = "\n".join(non_header_lines)
    if re.search(r"(?im)^(?:To:|Subject:|Channel type:|Channel:|Workspace:)", joined):
        return True
    return False


def pause() -> dict[str, Any]:
    st = load_state()
    st["paused"] = True
    save_state(st)
    return {"ok": True, "paused": True}


def resume() -> dict[str, Any]:
    st = load_state()
    st["paused"] = False
    save_state(st)
    return {"ok": True, "paused": False}


def status() -> dict[str, Any]:
    cfg = config.load_config()
    ap_cfg = cfg.get("autopilot", {})
    st = load_state()
    live = sessions.snapshot()
    providers = config.detect_installed_providers(cfg)
    installed = [k for k, v in providers.items() if v.get("installed") and v.get("enabled")]
    return {
        "ok": True,
        "enabled": bool(ap_cfg.get("enabled", True)) and not bool(st.get("paused", False)),
        "paused": bool(st.get("paused", False)),
        "last_tick_at": st.get("last_tick_at"),
        "last_summary": st.get("last_summary", ""),
        "runs_today": int(st.get("runs_today", 0)),
        "max_runs_per_day": int(ap_cfg.get("max_runs_per_day", 25)),
        "proactive_today": int(st.get("proactive_today", 0)),
        "max_proactive_per_day": int(ap_cfg.get("max_proactive_per_day", 3)),
        "active_workers": len(live.get("active", [])),
        "max_concurrent": int(ap_cfg.get("max_concurrent", 2)),
        "review_wip": len(live.get("review_ready", [])),
        "max_review_wip": int(ap_cfg.get("max_review_wip", 20)),
        "available_engines": installed,
    }


def tick(
    *,
    sync_connectors: bool = True,
    dispatch: bool = True,
    max_launch: int | None = None,
    dry_run: bool = False,
) -> dict[str, Any]:
    """Run one deterministic Autopilot sweep."""
    paths.ensure_layout()
    with lock_file().open("w", encoding="utf-8") as lf:
        try:
            fcntl.flock(lf, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return {"ok": True, "skipped": True, "reason": "autopilot tick already running"}

        cfg = config.load_config()
        ap_cfg = cfg.get("autopilot", {})
        st = load_state()
        now_ts = time.time()

        # 1. Maintenance: reap dead workers, prune closed review cards, reconcile sent emails
        reaped = sessions.reap_stale_sessions()
        pruned = sessions.prune_closed_reviews()
        reconcile_res = reconcile.reconcile()

        # 2. Universal Connector Sync (Fireflies, transcript folder, custom Teams/Slack/etc., optional email inbox)
        connector_res: dict[str, Any] = {"created": 0, "sources": {}}
        if sync_connectors:
            connector_res = connectors.sync_all()

        result: dict[str, Any] = {
            "ok": True,
            "ts": config.now_iso(),
            "reaped": reaped,
            "pruned": pruned,
            "reconciled": int(reconcile_res.get("updated", 0)),
            "connectors": connector_res,
            "launched": [],
            "skipped_reason": None,
        }

        if not dispatch:
            st["last_tick_at"] = result["ts"]
            st["last_summary"] = f"Synced connectors ({connector_res.get('created', 0)} new), reconciled {result['reconciled']}"
            save_state(st)
            return result

        if not ap_cfg.get("enabled", True) or st.get("paused", False):
            result["skipped_reason"] = "autopilot paused or disabled"
            st["last_tick_at"] = result["ts"]
            st["last_summary"] = "Autopilot paused"
            save_state(st)
            return result

        providers = config.detect_installed_providers(cfg)
        any_cli = any(v.get("installed") and v.get("enabled") for v in providers.values())
        if not any_cli:
            result["skipped_reason"] = "no enabled AI CLI installed"
            st["last_tick_at"] = result["ts"]
            st["last_summary"] = "No enabled AI CLI found on PATH"
            save_state(st)
            return result

        live = sessions.snapshot()
        active_list = live.get("active", [])
        review_list = live.get("review_ready", [])
        active_ids = {str(a.get("page_id") or "").lower() for a in active_list}
        review_ids = {str(r.get("page_id") or "").lower() for r in review_list}

        max_concurrent = int(ap_cfg.get("max_concurrent", 2))
        max_runs_day = int(ap_cfg.get("max_runs_per_day", 25))
        max_proactive_day = int(ap_cfg.get("max_proactive_per_day", 3))
        max_review_wip = int(ap_cfg.get("max_review_wip", 20))
        task_cooldown = int(ap_cfg.get("task_cooldown_seconds", 21600))
        proactive_cooldown = int(ap_cfg.get("proactive_cooldown_seconds", 28800))

        slots = max(0, max_concurrent - len(active_list))
        if max_launch is not None:
            slots = min(slots, max(0, max_launch))
        if slots <= 0:
            result["skipped_reason"] = f"concurrency cap reached ({len(active_list)}/{max_concurrent} active)"
            st["last_tick_at"] = result["ts"]
            st["last_summary"] = result["skipped_reason"]
            save_state(st)
            return result

        # Prune stale cooldowns (> 30 days)
        cutoff = now_ts - 30 * 86400
        st["task_cooldowns"] = {k: v for k, v in st["task_cooldowns"].items() if float(v or 0) >= cutoff}
        st["project_cooldowns"] = {k: v for k, v in st["project_cooldowns"].items() if float(v or 0) >= cutoff}

        # Tier 0: Unprocessed human decisions (answers / revisions) always run first
        for dec in sessions.pending_decisions(limit=slots):
            if slots <= 0:
                break
            pid = str(dec.get("page_id") or "").lower()
            if not pid or pid in active_ids:
                continue
            task = tasks_db.get_task(pid)
            if not task:
                sessions._mark_decision_dispatched(str(dec.get("decision_id") or ""), "missing_task")
                continue
            if dry_run:
                result["launched"].append({"tier": 0, "task_id": task["id"], "title": task["title"], "dry_run": True})
            else:
                res = worker.spawn_worker_for_task(
                    task["id"],
                    agent_name=str(dec.get("agent") or ""),
                    feedback=str(dec.get("answer") or dec.get("text") or ""),
                    reason=f"decision:{dec.get('decision_cli', 'revise')}",
                )
                if res.get("ok"):
                    sessions._mark_decision_dispatched(str(dec.get("decision_id") or ""), f"autopilot:{res.get('pid')}")
                    active_ids.add(task["page_id"].lower())
                    result["launched"].append({"tier": 0, "task_id": task["id"], "title": task["title"], "pid": res.get("pid")})
            slots -= 1

        # Tier 1: Eligible open `needs_me` tasks (respect WIP brake + daily cap + L0 project filter)
        if slots > 0 and len(review_list) < max_review_wip and int(st["runs_today"]) < max_runs_day:
            open_tasks = tasks_db.list_tasks(status="needs_me", limit=60)
            for task in open_tasks:
                if slots <= 0 or int(st["runs_today"]) >= max_runs_day:
                    break
                pid = str(task.get("page_id") or task["id"]).lower()
                tid = task["id"].lower()
                if pid in active_ids or tid in active_ids or pid in review_ids or tid in review_ids:
                    continue
                last_try = float(st["task_cooldowns"].get(tid) or 0)
                if now_ts - last_try < task_cooldown:
                    continue
                if _already_has_ready_draft(task):
                    continue
                proj = projects.match_project(f"{task['title']}\n{task.get('notes', '')}", client=task.get("client"))
                if proj and str(proj.get("autonomy_level") or "L1").upper() == "L0":
                    continue
                safe_ok, _ = worker.is_safe_for_autonomous_run(
                    task["title"],
                    f"{task.get('notes', '')}\n{task.get('proposed_action', '')}",
                    cfg,
                )
                if not safe_ok:
                    continue

                routed = agents.route_text(f"{task['title']}\n{task.get('notes', '')}")
                if dry_run:
                    result["launched"].append({
                        "tier": 1,
                        "task_id": task["id"],
                        "title": task["title"],
                        "agent": routed["agent"]["name"],
                        "dry_run": True,
                    })
                else:
                    res = worker.spawn_worker_for_task(
                        task["id"],
                        agent_name=routed["agent"]["name"],
                        reason="autopilot_tier1",
                    )
                    if res.get("ok"):
                        st["task_cooldowns"][tid] = now_ts
                        st["runs_today"] = int(st["runs_today"]) + 1
                        active_ids.add(pid)
                        result["launched"].append({
                            "tier": 1,
                            "task_id": task["id"],
                            "title": task["title"],
                            "agent": routed["agent"]["name"],
                            "pid": res.get("pid"),
                        })
                slots -= 1

        # Tier 2: Proactive Project Sweeps when queue is light and daily proactive quota has room
        if (
            slots > 0
            and not result["launched"]
            and len(review_list) < max(5, max_review_wip // 2)
            and int(st["proactive_today"]) < max_proactive_day
        ):
            for proj in projects.list_projects():
                if proj.get("status") == "archived":
                    continue
                autonomy = str(proj.get("autonomy_level") or "L1").upper()
                if autonomy not in ("L1", "L2", "L3"):
                    continue
                if not (proj.get("goals") or []):
                    continue
                slug = str(proj.get("slug") or "")
                last_proj = float(st["project_cooldowns"].get(slug) or 0)
                if now_ts - last_proj < proactive_cooldown:
                    continue
                if dry_run:
                    result["launched"].append({"tier": 2, "project": slug, "title": f"Proactive sweep: {proj['name']}", "dry_run": True})
                else:
                    res = worker.spawn_proactive_project_sweep(slug)
                    if res.get("ok"):
                        st["project_cooldowns"][slug] = now_ts
                        st["proactive_today"] = int(st["proactive_today"]) + 1
                        result["launched"].append({"tier": 2, "project": slug, "title": f"Proactive sweep: {proj['name']}", "pid": res.get("pid")})
                break

        st["last_tick_at"] = result["ts"]
        if result["launched"]:
            titles = [x.get("title", "")[:45] for x in result["launched"]]
            st["last_summary"] = f"Dispatched {len(titles)} task(s): " + "; ".join(titles)
        else:
            bits = []
            if connector_res.get("created", 0):
                bits.append(f"{connector_res['created']} new card(s) synced")
            if result["reconciled"]:
                bits.append(f"{result['reconciled']} card(s) reconciled")
            st["last_summary"] = " · ".join(bits) if bits else "All eligible tasks are up to date."
        save_state(st)
        result["summary"] = st["last_summary"]
        return result
