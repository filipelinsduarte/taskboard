"""Main `taskboard-brain` CLI matching TaskBoard SwiftUI app, Autopilot, Connectors, Service, and agent contracts."""

from __future__ import annotations

import argparse
import json
import sys
from typing import Any

from . import agents, autopilot, config, connectors, learning, paths, projects, service, sessions, tasks_db, worker


def build_context_markdown() -> str:
    cfg = config.load_config()
    lines = [
        f"# TaskBoard Brain Context ({cfg.get('user_name', 'User')})",
        f"_Generated {config.now_iso()} | Home: {paths.brain_home()}_",
        "",
    ]

    for title, fname in (
        ("Hard Rules", "hard-rules.md"),
        ("User Profile", "profile.md"),
        ("Learned Preferences", "LEARNED-PREFERENCES.md"),
        ("Design & Voice DNA", "design-and-voice-dna.md"),
        ("Founder Thinking DNA", "founder-thinking-dna.md"),
    ):
        fp = paths.memory_dir() / fname
        if fp.exists():
            txt = fp.read_text(encoding="utf-8", errors="replace").strip()
            if txt:
                lines.append(f"## {title}")
                lines.append(txt)
                lines.append("")

    projs = projects.list_projects()
    if projs:
        lines.append("## Active Projects & Autonomy Levels")
        lines.append("Autonomy tiers: L0=Track & Remind | L1=Proactive Drafts (default) | L2=Autonomous Build | L3=Scoped Autopilot.")
        for p in projs:
            if p.get("status") == "archived":
                continue
            lines.append(
                f"- **{p.get('name')}** (`{p.get('slug')}`) | Autonomy: **{p.get('autonomy_level', 'L1')}** | Lead: {p.get('lead_agent', 'Chief of Staff')}"
            )
            for g in p.get("goals") or []:
                lines.append(
                    f"  - Goal ({g.get('status', 'on_track')}, {g.get('progress', 0)}%): {g.get('title')}"
                    + (f" | Next: {g.get('next_step')}" if g.get("next_step") else "")
                )
        lines.append("")

    open_tasks = tasks_db.list_tasks(limit=25)
    if open_tasks:
        lines.append(f"## Open Tasks ({len(open_tasks)})")
        for t in open_tasks[:20]:
            prio = f" [{t['priority']}]" if t.get("priority") else ""
            lines.append(f"- [{t['status']}]{prio} {t['title']} (id: {t['id']})")
        lines.append("")

    return "\n".join(lines).strip() + "\n"


def cmd_doctor() -> dict[str, Any]:
    paths.ensure_layout()
    cfg = config.load_config()
    providers = config.detect_installed_providers(cfg)
    installed = [k for k, v in providers.items() if v.get("installed")]
    svc = service.status()
    return {
        "ok": True,
        "brain_home": str(paths.brain_home()),
        "tasks_db": str(paths.tasks_db_path()),
        "tasks_db_exists": paths.tasks_db_path().exists(),
        "user_name": cfg.get("user_name"),
        "remote_enabled": bool(cfg.get("remote", {}).get("enabled")),
        "installed_ai_clis": installed,
        "providers": providers,
        "agents_count": len(agents.list_agents()),
        "projects_count": len(projects.list_projects()),
        "autopilot": svc.get("autopilot"),
        "service": {
            "label": svc.get("label"),
            "installed": svc.get("installed"),
            "loaded": svc.get("loaded"),
        },
        "connectors_config": str(connectors.connectors_config_file()),
    }


def cmd_learn(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="taskboard-brain learn")
    parser.add_argument("--questions-json", action="store_true")
    parser.add_argument("--answer-id", default=None)
    parser.add_argument("--answer", default="")
    parser.add_argument("--detail", default="")
    parser.add_argument("--skip-id", default=None)
    parser.add_argument("--record", default=None)
    parser.add_argument("--kind", default="preference")
    parser.add_argument("--no-reindex", action="store_true")
    parser.add_argument("--generate-questions", action="store_true")
    parser.add_argument("--count", type=int, default=3)
    parser.add_argument("--add-question", default=None)
    parser.add_argument("--category", default="General")
    parser.add_argument("--why", default="")
    parser.add_argument("--options", nargs="*", default=[])
    parser.add_argument("--agent", default="Chief of Staff")
    ns = parser.parse_args(argv)

    if ns.questions_json:
        res = learning.build_payload()
    elif ns.answer_id:
        res = learning.answer_question(ns.answer_id, ns.answer, ns.detail)
    elif ns.skip_id:
        res = learning.skip_question(ns.skip_id)
    elif ns.record:
        res = learning.record_rule(ns.record, ns.kind)
    elif ns.generate_questions:
        res = learning.generate_questions(ns.count)
    elif ns.add_question:
        res = learning.add_question(
            ns.add_question,
            category=ns.category,
            why_it_matters=ns.why,
            options=ns.options,
            source_agent=ns.agent,
        )
    else:
        res = learning.build_payload()
    sys.stdout.write(json.dumps(res, ensure_ascii=False) + "\n")
    return 0 if res.get("ok", True) else 1


def cmd_sessions(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="taskboard-brain sessions")
    sub = parser.add_subparsers(dest="sub", required=True)

    p_live = sub.add_parser("live")
    p_live.add_argument("--json", action="store_true")

    p_retry = sub.add_parser("retry")
    p_retry.add_argument("target_id")

    p_start = sub.add_parser("start")
    p_start.add_argument("--page-id", required=True)
    p_start.add_argument("--title", required=True)
    p_start.add_argument("--agent", default="Chief of Staff")
    p_start.add_argument("--engine", default="local")
    p_start.add_argument("--model", default="")
    p_start.add_argument("--activity", default="Working on task")

    p_step = sub.add_parser("step")
    p_step.add_argument("sid")
    p_step.add_argument("label")
    p_step.add_argument("--phase", default="work")

    p_finish = sub.add_parser("finish")
    p_finish.add_argument("sid")
    p_finish.add_argument("--summary", action="append", default=[])
    p_finish.add_argument("--has-draft", action="store_true")
    p_finish.add_argument("--no-review", action="store_true")
    p_finish.add_argument("--error", default="")

    ns = parser.parse_args(argv)
    if ns.sub == "live":
        res = sessions.snapshot()
    elif ns.sub == "retry":
        res = sessions.retry_session(ns.target_id)
    elif ns.sub == "start":
        res = sessions.start_session(
            ns.page_id,
            ns.title,
            agent_name=ns.agent,
            engine=ns.engine,
            model=ns.model,
            activity=ns.activity,
        )
    elif ns.sub == "step":
        res = sessions.step_session(ns.sid, ns.label, phase=ns.phase) or {"ok": False, "error": "session not found"}
    elif ns.sub == "finish":
        res = sessions.finish_session(
            ns.sid,
            summary_points=ns.summary or None,
            has_draft=ns.has_draft,
            move_to_review=not ns.no_review,
            error=ns.error,
        ) or {"ok": False, "error": "session not found"}
    else:
        res = {"ok": False, "error": "unknown subcommand"}
    sys.stdout.write(json.dumps(res, ensure_ascii=False) + "\n")
    return 0


def cmd_autopilot(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="taskboard-brain autopilot")
    sub = parser.add_subparsers(dest="sub", required=True)

    p_tick = sub.add_parser("tick")
    p_tick.add_argument("--no-sync", action="store_true")
    p_tick.add_argument("--sync-only", action="store_true")
    p_tick.add_argument("--max-launch", type=int, default=None)
    p_tick.add_argument("--dry-run", action="store_true")

    sub.add_parser("status")
    sub.add_parser("pause")
    sub.add_parser("resume")

    p_clear = sub.add_parser("review-clear")
    p_clear.add_argument("--page-id", required=True)
    p_clear.add_argument("--reason", default="reviewed")
    p_clear.add_argument("--discard-reason", default=None)

    ns = parser.parse_args(argv)
    if ns.sub == "tick":
        res = autopilot.tick(
            sync_connectors=not ns.no_sync,
            dispatch=not ns.sync_only,
            max_launch=ns.max_launch,
            dry_run=ns.dry_run,
        )
    elif ns.sub == "status":
        res = autopilot.status()
    elif ns.sub == "pause":
        res = autopilot.pause()
    elif ns.sub == "resume":
        res = autopilot.resume()
    elif ns.sub == "review-clear":
        res = sessions.clear_review(ns.page_id, reason=ns.reason, discard_reason=ns.discard_reason)
    else:
        res = {"ok": False, "error": "unknown autopilot subcommand"}
    sys.stdout.write(json.dumps(res, ensure_ascii=False) + "\n")
    return 0 if res.get("ok", True) else 1


def cmd_worker(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="taskboard-brain worker")
    sub = parser.add_subparsers(dest="sub", required=True)

    p_run = sub.add_parser("run")
    p_run.add_argument("--task-id", required=True)
    p_run.add_argument("--agent", default="")
    p_run.add_argument("--feedback", default="")
    p_run.add_argument("--reason", default="manual")
    p_run.add_argument("--sid", default="")

    p_sweep = sub.add_parser("sweep-project")
    p_sweep.add_argument("--project", required=True)

    ns = parser.parse_args(argv)
    if ns.sub == "run":
        res = worker.run_task_worker(
            ns.task_id,
            agent_name=ns.agent,
            feedback=ns.feedback,
            reason=ns.reason,
            sid=ns.sid,
        )
    elif ns.sub == "sweep-project":
        res = worker.run_proactive_project_sweep(ns.project)
    else:
        res = {"ok": False, "error": "unknown worker subcommand"}
    sys.stdout.write(json.dumps(res, ensure_ascii=False) + "\n")
    return 0 if res.get("ok", True) else 1


def cmd_service(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="taskboard-brain service")
    sub = parser.add_subparsers(dest="sub", required=True)
    p_inst = sub.add_parser("install")
    p_inst.add_argument("--interval", type=int, default=None)
    p_inst.add_argument("--no-load", action="store_true")
    sub.add_parser("uninstall")
    sub.add_parser("status")
    ns = parser.parse_args(argv)

    if ns.sub == "install":
        res = service.install(interval_seconds=ns.interval, load=not ns.no_load)
    elif ns.sub == "uninstall":
        res = service.uninstall()
    else:
        res = service.status()
    sys.stdout.write(json.dumps(res, indent=2, ensure_ascii=False) + "\n")
    return 0 if res.get("ok", True) else 1


def cmd_connectors(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="taskboard-brain connectors")
    sub = parser.add_subparsers(dest="sub", required=True)
    sub.add_parser("list")
    sub.add_parser("sync")

    p_add = sub.add_parser("add")
    p_add.add_argument("--id", required=True)
    p_add.add_argument("--name", required=True)
    p_add.add_argument("--kind", default="messaging")
    p_add.add_argument("--command", nargs="+", required=True)
    p_add.add_argument("--agent", default="Operations & Comms")
    p_add.add_argument("--no-auto-work", action="store_true")
    p_add.add_argument("--notes", default="")

    p_en = sub.add_parser("enable")
    p_en.add_argument("id")
    p_dis = sub.add_parser("disable")
    p_dis.add_argument("id")
    p_rm = sub.add_parser("remove")
    p_rm.add_argument("id")

    ns = parser.parse_args(argv)
    if ns.sub == "list":
        res = connectors.list_connectors()
    elif ns.sub == "sync":
        res = connectors.sync_all()
    elif ns.sub == "add":
        res = connectors.add_custom_connector(
            ns.id,
            ns.name,
            ns.command,
            kind=ns.kind,
            auto_work=not ns.no_auto_work,
            default_agent=ns.agent,
            notes=ns.notes,
        )
    elif ns.sub == "enable":
        res = connectors.set_connector_enabled(ns.id, True)
    elif ns.sub == "disable":
        res = connectors.set_connector_enabled(ns.id, False)
    elif ns.sub == "remove":
        res = connectors.remove_custom_connector(ns.id)
    else:
        res = {"ok": False, "error": "unknown connectors subcommand"}
    sys.stdout.write(json.dumps(res, indent=2, ensure_ascii=False) + "\n")
    return 0 if res.get("ok", True) else 1


def cmd_note(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="taskboard-brain note")
    parser.add_argument("--agent", default="agent")
    parser.add_argument("--did", default="")
    parser.add_argument("--waiting", default="")
    parser.add_argument("--next", dest="next_step", default="")
    ns = parser.parse_args(argv)
    paths.ensure_layout()
    entry = {
        "ts": config.now_iso(),
        "agent": ns.agent,
        "did": ns.did,
        "waiting": ns.waiting,
        "next": ns.next_step,
    }
    log_path = paths.state_dir() / "agent-notes.jsonl"
    with log_path.open("a", encoding="utf-8") as fh:
        fh.write(json.dumps(entry, ensure_ascii=False) + "\n")
    sys.stdout.write(json.dumps({"ok": True, "entry": entry}) + "\n")
    return 0


def main(argv: list[str] | None = None) -> int:
    args = list(argv if argv is not None else sys.argv[1:])
    if not args or args[0] in ("-h", "--help"):
        sys.stdout.write(
            "Usage: taskboard-brain <init|context|doctor|learn|sessions|autopilot|worker|service|connectors|deliver-decision|note> [args]\n"
        )
        return 0

    cmd, rest = args[0], args[1:]
    if cmd == "init":
        p = argparse.ArgumentParser(prog="taskboard-brain init")
        p.add_argument("--user-name", default=None)
        p.add_argument("--email-signoff", default=None)
        p.add_argument("--force", action="store_true")
        ns = p.parse_args(rest)
        res = config.init_brain(user_name=ns.user_name, email_signoff=ns.email_signoff, force=ns.force)
        sys.stdout.write(json.dumps(res, indent=2, ensure_ascii=False) + "\n")
        return 0
    if cmd == "context":
        sys.stdout.write(build_context_markdown())
        return 0
    if cmd == "doctor":
        sys.stdout.write(json.dumps(cmd_doctor(), indent=2, ensure_ascii=False) + "\n")
        return 0
    if cmd == "learn":
        return cmd_learn(rest)
    if cmd == "sessions":
        return cmd_sessions(rest)
    if cmd == "autopilot":
        return cmd_autopilot(rest)
    if cmd == "worker":
        return cmd_worker(rest)
    if cmd == "service":
        return cmd_service(rest)
    if cmd == "connectors":
        return cmd_connectors(rest)
    if cmd == "deliver-decision":
        raw = sys.stdin.read().strip()
        payload = json.loads(raw) if raw else {}
        res = sessions.deliver_decision(payload)
        sys.stdout.write(json.dumps(res, ensure_ascii=False) + "\n")
        return 0
    if cmd == "note":
        return cmd_note(rest)

    sys.stderr.write(f"Unknown command: {cmd}\n")
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
