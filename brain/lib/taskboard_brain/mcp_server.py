"""Zero-dependency JSON-RPC 2.0 stdio MCP server for TaskBoard.

Works with Claude Code, Codex, Cursor, Windsurf, Gemini CLI, Antigravity, OpenCode, Cline,
and any other MCP-compatible AI coding agent.
"""

from __future__ import annotations

import json
import sys
from typing import Any

from . import __version__, agents, autopilot, cli, connectors, learning, projects, sessions, tasks_db

PROTOCOL_VERSION = "2024-11-05"

TOOLS: list[dict[str, Any]] = [
    {
        "name": "taskboard_context",
        "description": "Load the user's TaskBoard Brain context: hard rules, profile, learned preferences, active projects with L0-L3 autonomy tiers, and open tasks. Call this at the start of a session.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "tasks_list",
        "description": "List tasks from the local TaskBoard SQLite store, optionally filtered by status, client, or search query.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "status": {"type": "string", "description": "Filter by status: needs_me, in_progress, agent_review, waiting, scheduled, backlog, done, archived"},
                "client": {"type": "string"},
                "query": {"type": "string"},
                "include_archived": {"type": "boolean"},
                "limit": {"type": "integer"},
            },
        },
    },
    {
        "name": "tasks_get",
        "description": "Read the full details, notes, and draft/proposed action of a single TaskBoard card.",
        "inputSchema": {
            "type": "object",
            "properties": {"task_id": {"type": "string"}},
            "required": ["task_id"],
        },
    },
    {
        "name": "tasks_create",
        "description": "Create a new TaskBoard card (with optional email/Slack/plan draft in proposed_action). Always follow Drafts Only.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "title": {"type": "string"},
                "status": {"type": "string", "description": "Default: needs_me (or agent_review when delivering finished work)"},
                "kind": {"type": "string", "description": "task | follow_up | reminder | alert"},
                "notes": {"type": "string"},
                "proposed_action": {"type": "string", "description": "Ready-to-review draft or structured action plan"},
                "agent": {"type": "string"},
                "client": {"type": "string"},
                "person": {"type": "string"},
                "priority": {"type": "string", "description": "urgent | high | medium | low"},
                "due": {"type": "string", "description": "ISO date YYYY-MM-DD"},
                "source_url": {"type": "string"},
            },
            "required": ["title"],
        },
    },
    {
        "name": "tasks_update",
        "description": "Update a TaskBoard card's status, draft/proposed_action, priority, due date, or append a progress comment.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "task_id": {"type": "string"},
                "title": {"type": "string"},
                "status": {"type": "string"},
                "proposed_action": {"type": "string"},
                "comment": {"type": "string"},
                "agent": {"type": "string"},
                "priority": {"type": "string"},
                "due": {"type": "string"},
            },
            "required": ["task_id"],
        },
    },
    {
        "name": "sessions_start",
        "description": "Mark an agent session as actively running on a TaskBoard card so it appears live in the Agents working column.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "page_id": {"type": "string", "description": "Task ID or Notion page ID"},
                "title": {"type": "string"},
                "agent_name": {"type": "string"},
                "engine": {"type": "string", "description": "claude | codex | gemini | cursor | opencode | local"},
                "model": {"type": "string"},
                "activity": {"type": "string"},
            },
            "required": ["page_id", "title"],
        },
    },
    {
        "name": "sessions_step",
        "description": "Stream a live progress step for an active TaskBoard session.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "sid": {"type": "string"},
                "label": {"type": "string"},
                "phase": {"type": "string"},
            },
            "required": ["sid", "label"],
        },
    },
    {
        "name": "sessions_finish",
        "description": "Complete an active TaskBoard session and move the card into Agent review with summary bullet points.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "sid": {"type": "string"},
                "summary_points": {"type": "array", "items": {"type": "string"}},
                "has_draft": {"type": "boolean"},
                "move_to_review": {"type": "boolean"},
                "error": {"type": "string"},
            },
            "required": ["sid"],
        },
    },
    {
        "name": "sessions_add_deliverable",
        "description": "Attach a clickable deliverable (HTML preview, markdown report, localhost app URL, PDF, video, archive) to a TaskBoard card.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "page_id": {"type": "string"},
                "title": {"type": "string"},
                "kind": {"type": "string", "description": "html_preview | research_report | draft_markdown | local_app | pdf | video | archive | document"},
                "rel_path": {"type": "string", "description": "Local file path"},
                "url": {"type": "string"},
                "port": {"type": "integer"},
                "repo": {"type": "string"},
                "branch": {"type": "string"},
                "sid": {"type": "string"},
            },
            "required": ["page_id", "title"],
        },
    },
    {
        "name": "projects_list",
        "description": "List active projects, goals, and L0-L3 autonomy levels.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "projects_create",
        "description": "Create a new project with a lead agent and autonomy tier (L0-L3).",
        "inputSchema": {
            "type": "object",
            "properties": {
                "name": {"type": "string"},
                "summary": {"type": "string"},
                "autonomy_level": {"type": "string", "description": "L0 | L1 | L2 | L3"},
                "lead_agent": {"type": "string"},
                "checkin_cadence": {"type": "string", "description": "daily | 3x_week | weekly | manual"},
            },
            "required": ["name"],
        },
    },
    {
        "name": "projects_add_goal",
        "description": "Add a tracked goal to an existing project.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "project": {"type": "string"},
                "title": {"type": "string"},
                "target_date": {"type": "string"},
                "metric": {"type": "string"},
                "next_step": {"type": "string"},
            },
            "required": ["project", "title"],
        },
    },
    {
        "name": "projects_update_goal",
        "description": "Update a goal's progress (0-100), status, or next step.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "project": {"type": "string"},
                "goal_id": {"type": "string"},
                "status": {"type": "string"},
                "progress": {"type": "integer"},
                "next_step": {"type": "string"},
            },
            "required": ["project", "goal_id"],
        },
    },
    {
        "name": "projects_checkin",
        "description": "Log an accountability check-in on a project.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "project": {"type": "string"},
                "summary": {"type": "string"},
                "needs_user": {"type": "string"},
                "agent": {"type": "string"},
            },
            "required": ["project", "summary"],
        },
    },
    {
        "name": "agents_list",
        "description": "List all configured specialist agents in TaskBoard.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "agents_create",
        "description": "Create a new specialist agent in TaskBoard.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "name": {"type": "string"},
                "role": {"type": "string"},
                "summary": {"type": "string"},
                "keywords": {"type": "array", "items": {"type": "string"}},
                "responsibilities": {"type": "array", "items": {"type": "string"}},
            },
            "required": ["name", "role"],
        },
    },
    {
        "name": "learning_ask_question",
        "description": "Add a preference or clarification question to the user's Learning tab in TaskBoard.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "question": {"type": "string"},
                "category": {"type": "string"},
                "why_it_matters": {"type": "string"},
                "options": {"type": "array", "items": {"type": "string"}},
                "source_agent": {"type": "string"},
            },
            "required": ["question"],
        },
    },
    {
        "name": "learning_record_rule",
        "description": "Record a standing user preference or rule into Learned Preferences.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "rule": {"type": "string"},
                "category": {"type": "string"},
            },
            "required": ["rule"],
        },
    },
    {
        "name": "inbox_ingest",
        "description": "Ingest an incoming message, call transcript action item, or event from ANY external tool (Microsoft Teams, Slack, Discord, Granola, Fathom, Otter, Zoom, Linear, Jira, GitHub, email, webhook) with automatic deduplication and optional immediate autonomous agent dispatch.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "title": {"type": "string"},
                "source": {"type": "string", "description": "e.g. teams, slack, granola, fathom, otter, zoom, linear, jira, email, custom"},
                "channel": {"type": "string", "description": "e.g. Microsoft Teams, Slack, Email, Call Transcript"},
                "external_id": {"type": "string", "description": "Stable ID for deduplication"},
                "body": {"type": "string"},
                "person": {"type": "string"},
                "client": {"type": "string"},
                "url": {"type": "string"},
                "priority": {"type": "string", "description": "urgent | high | medium | low"},
                "kind": {"type": "string", "description": "task | follow_up | reminder | alert"},
                "agent": {"type": "string"},
                "proposed_action": {"type": "string"},
                "auto_work": {"type": "boolean", "description": "If true, immediately dispatch a background agent worker on this card"},
            },
            "required": ["title"],
        },
    },
    {
        "name": "autopilot_status",
        "description": "Inspect TaskBoard's local Autopilot status (enabled/paused, active workers, daily quota, review WIP, installed AI CLIs).",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "autopilot_tick",
        "description": "Trigger one deterministic Autopilot sweep right now (sync enabled connectors, reconcile sent emails, and dispatch eligible open tasks to background specialist workers).",
        "inputSchema": {
            "type": "object",
            "properties": {
                "sync_connectors": {"type": "boolean"},
                "dispatch": {"type": "boolean"},
                "dry_run": {"type": "boolean"},
            },
        },
    },
    {
        "name": "connectors_list",
        "description": "List all built-in and custom tool connectors configured in ~/.taskboard/config/connectors.json.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "connectors_add",
        "description": "Register a custom command connector for ANY external tool (Microsoft Teams, Slack, Discord, Granola, Fathom, Linear, Jira, etc.) that outputs JSON items to stdout.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "id": {"type": "string"},
                "name": {"type": "string"},
                "kind": {"type": "string", "description": "messaging | transcript | email | tracker | custom"},
                "command": {"type": "array", "items": {"type": "string"}},
                "default_agent": {"type": "string"},
                "auto_work": {"type": "boolean"},
                "notes": {"type": "string"},
            },
            "required": ["id", "name", "command"],
        },
    },
]


def _call_tool(name: str, args: dict[str, Any]) -> Any:
    if name == "taskboard_context":
        return {"context": cli.build_context_markdown()}
    if name == "tasks_list":
        return {
            "tasks": tasks_db.list_tasks(
                status=args.get("status"),
                client=args.get("client"),
                query=args.get("query"),
                include_archived=bool(args.get("include_archived", False)),
                limit=int(args.get("limit", 50)),
            )
        }
    if name == "tasks_get":
        t = tasks_db.get_task(str(args["task_id"]))
        return {"ok": t is not None, "task": t}
    if name == "tasks_create":
        return {
            "ok": True,
            "task": tasks_db.create_task(
                str(args["title"]),
                status=str(args.get("status", "needs_me")),
                kind=str(args.get("kind", "task")),
                notes=str(args.get("notes", "")),
                proposed_action=str(args.get("proposed_action", "")),
                agent=args.get("agent"),
                client=args.get("client"),
                person=args.get("person"),
                priority=args.get("priority"),
                due=args.get("due"),
                source_url=args.get("source_url"),
            ),
        }
    if name == "tasks_update":
        return {
            "ok": True,
            "task": tasks_db.update_task(
                str(args["task_id"]),
                title=args.get("title"),
                status=args.get("status"),
                proposed_action=args.get("proposed_action"),
                comment=args.get("comment"),
                agent=args.get("agent"),
                priority=args.get("priority"),
                due=args.get("due"),
            ),
        }
    if name == "sessions_start":
        return {
            "ok": True,
            "session": sessions.start_session(
                str(args["page_id"]),
                str(args["title"]),
                agent_name=str(args.get("agent_name", "Coding Agent")),
                engine=str(args.get("engine", "mcp")),
                model=str(args.get("model", "")),
                activity=str(args.get("activity", "Working on task")),
            ),
        }
    if name == "sessions_step":
        res = sessions.step_session(str(args["sid"]), str(args["label"]), phase=str(args.get("phase", "work")))
        return {"ok": res is not None, "session": res}
    if name == "sessions_finish":
        res = sessions.finish_session(
            str(args["sid"]),
            summary_points=args.get("summary_points"),
            has_draft=bool(args.get("has_draft", False)),
            move_to_review=bool(args.get("move_to_review", True)),
            error=str(args.get("error", "")),
        )
        return {"ok": res is not None, "session": res}
    if name == "sessions_add_deliverable":
        return {
            "ok": True,
            "deliverable": sessions.add_deliverable(
                str(args["page_id"]),
                title=str(args["title"]),
                kind=str(args.get("kind", "document")),
                rel_path=str(args.get("rel_path", "")),
                url=args.get("url"),
                port=args.get("port"),
                repo=args.get("repo"),
                branch=args.get("branch"),
                sid=str(args.get("sid", "")),
            ),
        }
    if name == "projects_list":
        return {"projects": projects.list_projects()}
    if name == "projects_create":
        return {
            "ok": True,
            "project": projects.create_project(
                str(args["name"]),
                summary=str(args.get("summary", "")),
                autonomy_level=str(args.get("autonomy_level", "L1")),
                lead_agent=str(args.get("lead_agent", "Chief of Staff")),
                checkin_cadence=str(args.get("checkin_cadence", "daily")),
            ),
        }
    if name == "projects_add_goal":
        return {
            "ok": True,
            "goal": projects.add_goal(
                str(args["project"]),
                str(args["title"]),
                target_date=str(args.get("target_date", "")),
                metric=str(args.get("metric", "")),
                next_step=str(args.get("next_step", "")),
            ),
        }
    if name == "projects_update_goal":
        return {
            "ok": True,
            "goal": projects.update_goal(
                str(args["project"]),
                str(args["goal_id"]),
                status=args.get("status"),
                progress=args.get("progress"),
                next_step=args.get("next_step"),
            ),
        }
    if name == "projects_checkin":
        return {
            "ok": True,
            "checkin": projects.log_checkin(
                str(args["project"]),
                str(args["summary"]),
                needs_user=str(args.get("needs_user", "")),
                agent=str(args.get("agent", "")),
            ),
        }
    if name == "agents_list":
        return {"agents": agents.list_agents()}
    if name == "agents_create":
        return {
            "ok": True,
            "agent": agents.create_agent(
                str(args["name"]),
                str(args["role"]),
                summary=str(args.get("summary", "")),
                keywords=args.get("keywords"),
                responsibilities=args.get("responsibilities"),
            ),
        }
    if name == "learning_ask_question":
        return learning.add_question(
            str(args["question"]),
            category=str(args.get("category", "General")),
            why_it_matters=str(args.get("why_it_matters", "")),
            options=args.get("options"),
            source_agent=str(args.get("source_agent", "Coding Agent")),
        )
    if name == "learning_record_rule":
        return learning.record_rule(str(args["rule"]), kind=str(args.get("category", "preference")))
    if name == "inbox_ingest":
        return connectors.ingest_event(args, auto_spawn=bool(args.get("auto_work", False)))
    if name == "autopilot_status":
        return autopilot.status()
    if name == "autopilot_tick":
        return autopilot.tick(
            sync_connectors=bool(args.get("sync_connectors", True)),
            dispatch=bool(args.get("dispatch", True)),
            dry_run=bool(args.get("dry_run", False)),
        )
    if name == "connectors_list":
        return connectors.list_connectors()
    if name == "connectors_add":
        return connectors.add_custom_connector(
            str(args["id"]),
            str(args["name"]),
            [str(x) for x in (args.get("command") or [])],
            kind=str(args.get("kind", "messaging")),
            auto_work=bool(args.get("auto_work", True)),
            default_agent=str(args.get("default_agent", "Operations & Comms")),
            notes=str(args.get("notes", "")),
        )
    raise ValueError(f"Unknown tool: {name}")


def _send(msg: dict[str, Any]) -> None:
    sys.stdout.write(json.dumps(msg, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def handle_message(msg: dict[str, Any]) -> dict[str, Any] | None:
    method = msg.get("method")
    req_id = msg.get("id")
    params = msg.get("params") or {}

    if method == "notifications/initialized":
        return None
    if method == "initialize":
        return {
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {
                "protocolVersion": PROTOCOL_VERSION,
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "taskboard", "version": __version__},
            },
        }
    if method == "ping":
        return {"jsonrpc": "2.0", "id": req_id, "result": {}}
    if method == "tools/list":
        return {"jsonrpc": "2.0", "id": req_id, "result": {"tools": TOOLS}}
    if method == "tools/call":
        tool_name = params.get("name", "")
        tool_args = params.get("arguments") or {}
        try:
            result = _call_tool(tool_name, tool_args)
            text = result["context"] if isinstance(result, dict) and set(result.keys()) == {"context"} else json.dumps(result, indent=2, ensure_ascii=False)
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {"content": [{"type": "text", "text": text}], "isError": False},
            }
        except Exception as exc:
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {"content": [{"type": "text", "text": f"Error: {exc}"}], "isError": True},
            }
    if req_id is None:
        return None
    return {
        "jsonrpc": "2.0",
        "id": req_id,
        "error": {"code": -32601, "message": f"Method not found: {method}"},
    }


def main() -> int:
    for raw in sys.stdin:
        line = raw.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except Exception:
            continue
        resp = handle_message(msg)
        if resp is not None:
            _send(resp)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

