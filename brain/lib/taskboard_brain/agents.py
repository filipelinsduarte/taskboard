"""Agent directory and starter specialist roster (~/.taskboard/config/agents.json)."""

from __future__ import annotations

import re
import uuid
from pathlib import Path
from typing import Any

from . import config, paths


def brain_agents_file() -> Path:
    return paths.config_dir() / "agents.json"


def slugify(raw: str) -> str:
    s = re.sub(r"[^a-z0-9]+", "-", raw.strip().lower()).strip("-")
    return s or f"agent-{uuid.uuid4().hex[:6]}"


STARTER_AGENTS: list[dict[str, Any]] = [
    {
        "id": "agent-chief-of-staff",
        "name": "Chief of Staff",
        "slug": "chief-of-staff",
        "kind": "brain",
        "platform": "TaskBoard Brain",
        "role": "Coordinates priorities, routes incoming tasks, synthesizes daily briefs, and keeps projects on track.",
        "summary": "Executive coordinator across all projects, inboxes, and specialist agents.",
        "domains": ["strategy", "coordination", "triage", "priorities"],
        "keywords": ["priority", "brief", "schedule", "plan", "summary", "triage", "status"],
        "responsibilities": [
            "Route new requests to the right specialist agent",
            "Keep project goals and check-ins up to date",
            "Prepare concise drafts for review in Needs me"
        ],
        "routines": [{"name": "Daily priority brief", "schedule": "Weekdays at 09:00"}],
        "memory": ["Always follow Hard Rules: drafts only, verify facts, never send externally without approval."],
        "skills": ["task-triage", "executive-briefs", "agent-routing"],
        "connectors": ["taskboard_mcp", "gmail", "outlook", "slack", "notion"],
        "default_engine": "auto",
        "can_send": False,
        "manual_path": "agents/chief-of-staff.md",
    },
    {
        "id": "agent-software-engineer",
        "name": "Software Engineer",
        "slug": "software-engineer",
        "kind": "coding",
        "platform": "TaskBoard Brain",
        "role": "Builds features, fixes bugs, writes tests, reviews PRs, and launches local previews.",
        "summary": "Hands-on engineering specialist connected to your coding agents and local repositories.",
        "domains": ["engineering", "code", "debugging", "testing"],
        "keywords": ["bug", "pr", "pull request", "feature", "build", "test", "refactor", "api", "ui", "github"],
        "responsibilities": [
            "Investigate bugs and prepare clean branch fixes with tests",
            "Register HTML previews and localhost URLs as TaskBoard deliverables",
            "Propose PRs and wait for explicit approval before pushing or merging"
        ],
        "routines": [],
        "memory": ["Never commit, push, or deploy without approval."],
        "skills": ["debugging", "tdd", "code-review", "architecture"],
        "connectors": ["taskboard_mcp", "git", "github", "notion"],
        "default_engine": "auto",
        "can_send": False,
        "manual_path": "agents/software-engineer.md",
    },
    {
        "id": "agent-research-analyst",
        "name": "Research Analyst",
        "slug": "research-analyst",
        "kind": "specialist",
        "platform": "TaskBoard Brain",
        "role": "Researches markets, competitors, technical options, and customer questions with verified sources.",
        "summary": "Deep research and structured comparisons with zero invented facts.",
        "domains": ["research", "analysis", "competitive", "data"],
        "keywords": ["research", "compare", "audit", "analysis", "benchmark", "report", "pricing", "market"],
        "responsibilities": [
            "Gather verified evidence and links before recommending decisions",
            "Publish clean markdown or HTML reports to Agent review"
        ],
        "routines": [],
        "memory": ["Always cite sources and flag missing data instead of guessing."],
        "skills": ["competitive-research", "data-synthesis", "fact-checking"],
        "connectors": ["taskboard_mcp", "web", "notion"],
        "default_engine": "auto",
        "can_send": False,
        "manual_path": "agents/research-analyst.md",
    },
    {
        "id": "agent-content-writer",
        "name": "Content & Writing",
        "slug": "content-writer",
        "kind": "specialist",
        "platform": "TaskBoard Brain",
        "role": "Drafts articles, docs, announcements, newsletters, and social posts in your exact voice.",
        "summary": "Editorial writer guided by your Taste Lab voice rules.",
        "domains": ["writing", "content", "docs", "marketing"],
        "keywords": ["blog", "article", "post", "newsletter", "copy", "landing page", "docs", "announcement", "linkedin"],
        "responsibilities": [
            "Draft clear, human copy matching Learned Preferences and Taste Lab DNA",
            "Queue final copy in Agent review for approval"
        ],
        "routines": [],
        "memory": ["Keep language plain, short, and concrete."],
        "skills": ["copywriting", "technical-writing", "editing"],
        "connectors": ["taskboard_mcp", "notion"],
        "default_engine": "auto",
        "can_send": False,
        "manual_path": "agents/content-writer.md",
    },
    {
        "id": "agent-operations-comms",
        "name": "Operations & Comms",
        "slug": "operations-comms",
        "kind": "specialist",
        "platform": "TaskBoard Brain",
        "role": "Monitors follow-ups, prepares email and Slack reply drafts, and tracks open loops.",
        "summary": "Keeps client, partner, and team replies ready to review and send.",
        "domains": ["email", "slack", "teams", "messaging", "follow-ups", "operations"],
        "keywords": ["reply", "follow up", "follow-up", "email", "slack", "teams", "microsoft teams", "discord", "transcript", "granola", "fathom", "otter", "fireflies", "invoice", "meeting", "call", "client", "partner"],
        "responsibilities": [
            "Draft real replies in the user's voice on the exact channel the thread came from",
            "Track waiting-on-others threads and surface stalled loops"
        ],
        "routines": [{"name": "Open-loop sweep", "schedule": "Daily at 10:00"}],
        "memory": ["Drafts only: hold the real final message, never instructions."],
        "skills": ["inbox-triage", "client-comms", "meeting-followups"],
        "connectors": ["taskboard_mcp", "gmail", "outlook", "slack", "teams", "transcripts"],
        "default_engine": "auto",
        "can_send": False,
        "manual_path": "agents/operations-comms.md",
    },
]


def _render_manual(agent: dict[str, Any]) -> str:
    lines = [
        f"# {agent['name']}",
        "",
        f"**Role:** {agent.get('role', '')}",
        "",
        "## Responsibilities",
    ]
    for r in agent.get("responsibilities") or []:
        lines.append(f"- {r}")
    lines.extend([
        "",
        "## TaskBoard Access",
        f"- List tasks: `taskboard-tools taskboard list --agent {agent['slug']}`",
        "- Read task: `taskboard-tools taskboard get <task_id>`",
        f"- Create task: `taskboard-tools taskboard create --title \"...\" --agent {agent['slug']} --draft \"...\"`",
        f"- Update task: `taskboard-tools taskboard update <task_id> --status agent_review --comment \"...\" --agent \"{agent['name']}\"`",
        "- Or call the `taskboard` MCP server tools directly.",
        "- Always follow Drafts Only: prepare drafts in TaskBoard and wait for explicit approval before sending externally.",
    ])
    return "\n".join(lines) + "\n"


def _sync_taskos_agents_json(agents_list: list[dict[str, Any]]) -> None:
    today = config.today_iso()
    ui_agents = []
    for a in agents_list:
        ui_agents.append({
            "id": a.get("id") or str(uuid.uuid4()).lower(),
            "name": a.get("name", "Agent"),
            "platform": a.get("platform", "TaskBoard Brain"),
            "role": a.get("role", ""),
            "summary": a.get("summary") or a.get("notes") or a.get("role", ""),
            "responsibilities": a.get("responsibilities") or [],
            "routines": a.get("routines") or [],
            "memory": a.get("memory") or [],
            "skills": a.get("skills") or [],
            "connectors": a.get("connectors") or ["taskboard_mcp"],
            "recentWork": a.get("recentWork") or [],
        })
    payload = {
        "updatedAt": today,
        "architectureVersion": "2.0-unified",
        "universalToolAccess": True,
        "agents": ui_agents,
    }
    config.atomic_write_json(paths.taskos_agents_path(), payload)


def ensure_starter_agents(force: bool = False) -> None:
    target = brain_agents_file()
    if force or not target.exists():
        doc = {
            "version": 2,
            "updated": config.today_iso(),
            "agents": STARTER_AGENTS,
        }
        config.atomic_write_json(target, doc)
        for a in STARTER_AGENTS:
            manual = paths.brain_home() / a["manual_path"]
            if force or not manual.exists():
                config.atomic_write_text(manual, _render_manual(a))
        _sync_taskos_agents_json(STARTER_AGENTS)
    elif not paths.taskos_agents_path().exists():
        _sync_taskos_agents_json(list_agents())


def list_agents() -> list[dict[str, Any]]:
    ensure_starter_agents()
    doc = config.read_json(brain_agents_file(), {"agents": STARTER_AGENTS})
    agents = doc.get("agents")
    return agents if isinstance(agents, list) else list(STARTER_AGENTS)


def create_agent(
    name: str,
    role: str,
    *,
    summary: str = "",
    domains: list[str] | None = None,
    keywords: list[str] | None = None,
    responsibilities: list[str] | None = None,
    connectors: list[str] | None = None,
    default_engine: str = "auto",
) -> dict[str, Any]:
    ensure_starter_agents()
    doc = config.read_json(brain_agents_file(), {"version": 2, "updated": config.today_iso(), "agents": []})
    agents_list = doc.get("agents") if isinstance(doc.get("agents"), list) else []
    slug = slugify(name)
    existing = {str(a.get("slug", "")).lower() for a in agents_list}
    if slug in existing:
        slug = f"{slug}-{uuid.uuid4().hex[:4]}"
    entry = {
        "id": f"agent-{uuid.uuid4().hex[:8]}",
        "name": name.strip(),
        "slug": slug,
        "kind": "specialist",
        "platform": "TaskBoard Brain",
        "role": role.strip(),
        "summary": summary.strip() or role.strip(),
        "domains": domains or [slug],
        "keywords": keywords or [slug],
        "responsibilities": responsibilities or [],
        "routines": [],
        "memory": [],
        "skills": [],
        "connectors": connectors or ["taskboard_mcp"],
        "default_engine": default_engine or "auto",
        "can_send": False,
        "manual_path": f"agents/{slug}.md",
    }
    agents_list.append(entry)
    doc["updated"] = config.today_iso()
    doc["agents"] = agents_list
    config.atomic_write_json(brain_agents_file(), doc)
    config.atomic_write_text(paths.brain_home() / entry["manual_path"], _render_manual(entry))
    _sync_taskos_agents_json(agents_list)
    return entry


def route_text(text: str) -> dict[str, Any]:
    """Match incoming task/prompt text to the best specialist agent."""
    low = text.lower()
    agents_list = list_agents()
    best = None
    best_score = 0
    matched_reasons: list[str] = []
    for agent in agents_list:
        if agent.get("slug") == "chief-of-staff":
            continue
        hits = [kw for kw in (agent.get("keywords") or []) if kw and kw.lower() in low]
        if len(hits) > best_score:
            best_score = len(hits)
            best = agent
            matched_reasons = [f"Matched keyword: {h}" for h in hits[:3]]
    if best is None:
        best = next((a for a in agents_list if a.get("slug") == "chief-of-staff"), agents_list[0])
        matched_reasons = ["Routed to Chief of Staff by default"]
    cfg = config.load_config()
    providers = config.detect_installed_providers(cfg)
    chosen_engine = best.get("default_engine", "auto")
    if chosen_engine == "auto":
        for cand in config.PROVIDER_ORDER:
            if providers.get(cand, {}).get("installed") and providers.get(cand, {}).get("enabled"):
                chosen_engine = cand
                break
        else:
            chosen_engine = "local"
    return {
        "agent": {"id": best.get("id", ""), "name": best.get("name", "Chief of Staff")},
        "engine": chosen_engine,
        "assigned_label": f"{best.get('name', 'Chief of Staff')} via {chosen_engine}",
        "reasons": matched_reasons,
    }
