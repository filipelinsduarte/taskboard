"""Projects, goals, check-ins, and L0-L3 autonomy tiers (~/.taskboard/config/projects.json)."""

from __future__ import annotations

import re
import uuid
from pathlib import Path
from typing import Any

from . import config, paths


def projects_file() -> Path:
    return paths.config_dir() / "projects.json"


def slugify(raw: str) -> str:
    s = re.sub(r"[^a-z0-9]+", "-", raw.strip().lower()).strip("-")
    return s or f"project-{uuid.uuid4().hex[:6]}"


def starter_projects() -> dict[str, Any]:
    now = config.now_iso()
    return {
        "version": 1,
        "updated_at": now,
        "projects": [
            {
                "id": "proj-main-product",
                "name": "Main Product",
                "slug": "main-product",
                "summary": "Core product roadmap, engineering tasks, and launch milestones.",
                "color": "#3B82F6",
                "icon": "hammer.fill",
                "status": "active",
                "autonomy_level": "L1",
                "autonomy_notes": "Proactively research and prepare drafts or local branch proposals. Ask before sending externally or merging.",
                "lead_agent": "Chief of Staff",
                "team_agents": ["Chief of Staff", "Software Engineer", "Research Analyst"],
                "checkin_cadence": "daily",
                "nudge_channels": ["taskboard"],
                "keywords": ["product", "feature", "bug", "roadmap", "release"],
                "clients": [],
                "repos": [],
                "session_hints": [],
                "goals": [
                    {
                        "id": "goal-starter-1",
                        "title": "Connect tools and customize your first workflow",
                        "target_date": "",
                        "status": "on_track",
                        "progress": 25,
                        "owner_agent": "Chief of Staff",
                        "autonomy_override": None,
                        "metric": "Core integrations live",
                        "next_step": "Open Settings -> Connections to link Gmail, Outlook, Slack, or Notion",
                        "updated_at": now,
                    }
                ],
                "checkins": [],
                "created_at": now,
                "updated_at": now,
            },
            {
                "id": "proj-personal-ops",
                "name": "Personal & Ops",
                "slug": "personal-ops",
                "summary": "Inbox triage, follow-ups, scheduling, and recurring weekly ops.",
                "color": "#10B981",
                "icon": "tray.full.fill",
                "status": "active",
                "autonomy_level": "L1",
                "autonomy_notes": "Keep replies drafted cleanly in Needs me. Never send without approval.",
                "lead_agent": "Chief of Staff",
                "team_agents": ["Chief of Staff", "Operations & Comms"],
                "checkin_cadence": "weekly",
                "nudge_channels": ["taskboard"],
                "keywords": ["inbox", "email", "follow-up", "calendar", "ops"],
                "clients": [],
                "repos": [],
                "session_hints": [],
                "goals": [],
                "checkins": [],
                "created_at": now,
                "updated_at": now,
            },
        ],
    }


def ensure_starter_projects(force: bool = False) -> None:
    target = projects_file()
    if force or not target.exists():
        config.atomic_write_json(target, starter_projects())


def load_doc() -> dict[str, Any]:
    ensure_starter_projects()
    doc = config.read_json(projects_file(), starter_projects())
    if not isinstance(doc, dict) or not isinstance(doc.get("projects"), list):
        doc = starter_projects()
    return doc


def save_doc(doc: dict[str, Any]) -> None:
    doc["updated_at"] = config.now_iso()
    config.atomic_write_json(projects_file(), doc)


def list_projects() -> list[dict[str, Any]]:
    return load_doc().get("projects", [])


def get_project(ref: str) -> dict[str, Any] | None:
    needle = ref.strip().lower()
    for p in list_projects():
        if p.get("id", "").lower() == needle or p.get("slug", "").lower() == needle or p.get("name", "").lower() == needle:
            return p
    return None


def match_project(text: str, client: str | None = None) -> dict[str, Any] | None:
    """Match a task's title/notes/client against active projects to resolve its autonomy tier (L0-L3)."""
    hay = f"{text or ''} {client or ''}".lower()
    if not hay.strip():
        return None
    best: dict[str, Any] | None = None
    best_score = 0
    for proj in list_projects():
        if proj.get("status") == "archived":
            continue
        score = 0
        name = str(proj.get("name") or "").strip().lower()
        slug = str(proj.get("slug") or "").strip().lower()
        if name and name in hay:
            score += 4
        if slug and slug in hay:
            score += 3
        for cl in proj.get("clients") or []:
            c = str(cl or "").strip().lower()
            if c and c in hay:
                score += 4
        for kw in proj.get("keywords") or []:
            k = str(kw or "").strip().lower()
            if k and len(k) >= 3 and k in hay:
                score += 1
        if score > best_score:
            best_score = score
            best = proj
    return best if best_score > 0 else None


def create_project(
    name: str,
    summary: str = "",
    autonomy_level: str = "L1",
    lead_agent: str = "Chief of Staff",
    checkin_cadence: str = "daily",
    keywords: list[str] | None = None,
) -> dict[str, Any]:
    doc = load_doc()
    now = config.now_iso()
    slug = slugify(name)
    existing_slugs = {p.get("slug") for p in doc["projects"]}
    if slug in existing_slugs:
        slug = f"{slug}-{uuid.uuid4().hex[:4]}"
    level = autonomy_level.upper() if autonomy_level.upper() in {"L0", "L1", "L2", "L3"} else "L1"
    proj = {
        "id": f"proj-{slug}",
        "name": name.strip(),
        "slug": slug,
        "summary": summary.strip(),
        "color": "#3B82F6",
        "icon": "folder.fill",
        "status": "active",
        "autonomy_level": level,
        "autonomy_notes": "",
        "lead_agent": lead_agent or "Chief of Staff",
        "team_agents": [lead_agent or "Chief of Staff"],
        "checkin_cadence": checkin_cadence if checkin_cadence in {"daily", "3x_week", "weekly", "manual"} else "daily",
        "nudge_channels": ["taskboard"],
        "keywords": keywords or [slug],
        "clients": [],
        "repos": [],
        "session_hints": [],
        "goals": [],
        "checkins": [],
        "created_at": now,
        "updated_at": now,
    }
    doc["projects"].append(proj)
    save_doc(doc)
    return proj


def add_goal(
    project_ref: str,
    title: str,
    *,
    target_date: str = "",
    owner_agent: str = "Chief of Staff",
    metric: str = "",
    next_step: str = "",
    autonomy_override: str | None = None,
) -> dict[str, Any]:
    doc = load_doc()
    now = config.now_iso()
    needle = project_ref.strip().lower()
    for p in doc["projects"]:
        if needle in {p.get("id", "").lower(), p.get("slug", "").lower(), p.get("name", "").lower()}:
            goal = {
                "id": f"goal-{uuid.uuid4().hex[:8]}",
                "title": title.strip(),
                "target_date": target_date.strip(),
                "status": "on_track",
                "progress": 0,
                "owner_agent": owner_agent or p.get("lead_agent", "Chief of Staff"),
                "autonomy_override": autonomy_override.upper() if autonomy_override and autonomy_override.upper() in {"L0", "L1", "L2", "L3"} else None,
                "metric": metric.strip(),
                "next_step": next_step.strip(),
                "updated_at": now,
            }
            p.setdefault("goals", []).append(goal)
            p["updated_at"] = now
            save_doc(doc)
            return goal
    raise KeyError(f"Project not found: {project_ref}")


def update_goal(
    project_ref: str,
    goal_id: str,
    *,
    status: str | None = None,
    progress: int | None = None,
    next_step: str | None = None,
    metric: str | None = None,
) -> dict[str, Any]:
    doc = load_doc()
    now = config.now_iso()
    needle = project_ref.strip().lower()
    for p in doc["projects"]:
        if needle in {p.get("id", "").lower(), p.get("slug", "").lower(), p.get("name", "").lower()}:
            for g in p.get("goals", []):
                if g.get("id") == goal_id:
                    if status and status in {"on_track", "at_risk", "blocked", "achieved", "paused"}:
                        g["status"] = status
                    if progress is not None:
                        g["progress"] = max(0, min(100, int(progress)))
                    if next_step is not None:
                        g["next_step"] = next_step.strip()
                    if metric is not None:
                        g["metric"] = metric.strip()
                    g["updated_at"] = now
                    p["updated_at"] = now
                    save_doc(doc)
                    return g
    raise KeyError(f"Goal not found: {project_ref}/{goal_id}")


def log_checkin(project_ref: str, summary: str, needs_user: str = "", agent: str = "") -> dict[str, Any]:
    doc = load_doc()
    now = config.now_iso()
    needle = project_ref.strip().lower()
    for p in doc["projects"]:
        if needle in {p.get("id", "").lower(), p.get("slug", "").lower(), p.get("name", "").lower()}:
            entry = {
                "id": f"chk-{uuid.uuid4().hex[:8]}",
                "ts": now,
                "agent": agent.strip() or p.get("lead_agent", "Chief of Staff"),
                "summary": summary.strip(),
                "needs_user": needs_user.strip(),
                "channel": "+".join(p.get("nudge_channels") or ["taskboard"]),
            }
            p.setdefault("checkins", []).append(entry)
            p["checkins"] = p["checkins"][-40:]
            p["updated_at"] = now
            save_doc(doc)
            return entry
    raise KeyError(f"Project not found: {project_ref}")
