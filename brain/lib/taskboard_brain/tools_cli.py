"""`taskboard-tools` CLI for agents and scripts (taskboard, projects, agents, macbook)."""

from __future__ import annotations

import argparse
import json
import sys

from . import agents, connectors, projects, sessions, tasks_db


def _print(obj: object) -> None:
    sys.stdout.write(json.dumps(obj, indent=2, ensure_ascii=False) + "\n")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="taskboard-tools")
    sub = parser.add_subparsers(dest="group", required=True)

    # taskboard group
    p_tb = sub.add_parser("taskboard")
    tb_sub = p_tb.add_subparsers(dest="action", required=True)

    p_list = tb_sub.add_parser("list")
    p_list.add_argument("--status", default=None)
    p_list.add_argument("--client", default=None)
    p_list.add_argument("--query", default=None)
    p_list.add_argument("--agent", default=None)
    p_list.add_argument("--limit", type=int, default=50)
    p_list.add_argument("--all", action="store_true")

    p_get = tb_sub.add_parser("get")
    p_get.add_argument("task_id")

    p_create = tb_sub.add_parser("create")
    p_create.add_argument("--title", required=True)
    p_create.add_argument("--status", default="needs_me")
    p_create.add_argument("--agent", default=None)
    p_create.add_argument("--draft", default="")
    p_create.add_argument("--notes", default="")
    p_create.add_argument("--client", default=None)
    p_create.add_argument("--priority", default=None)
    p_create.add_argument("--due", default=None)
    p_create.add_argument("--kind", default="task")

    p_upd = tb_sub.add_parser("update")
    p_upd.add_argument("task_id")
    p_upd.add_argument("--title", default=None)
    p_upd.add_argument("--status", default=None)
    p_upd.add_argument("--draft", default=None)
    p_upd.add_argument("--comment", default=None)
    p_upd.add_argument("--agent", default=None)
    p_upd.add_argument("--priority", default=None)
    p_upd.add_argument("--due", default=None)

    # projects group
    p_proj = sub.add_parser("projects")
    proj_sub = p_proj.add_subparsers(dest="action", required=True)
    proj_sub.add_parser("list")
    p_pget = proj_sub.add_parser("get")
    p_pget.add_argument("ref")
    p_pcreate = proj_sub.add_parser("create")
    p_pcreate.add_argument("--name", required=True)
    p_pcreate.add_argument("--summary", default="")
    p_pcreate.add_argument("--autonomy", default="L1")
    p_pcreate.add_argument("--lead", default="Chief of Staff")
    p_pgoal = proj_sub.add_parser("add-goal")
    p_pgoal.add_argument("ref")
    p_pgoal.add_argument("--title", required=True)
    p_pgoal.add_argument("--target-date", default="")
    p_pgoal.add_argument("--metric", default="")
    p_pgoal.add_argument("--next-step", default="")
    p_pchk = proj_sub.add_parser("checkin")
    p_pchk.add_argument("ref")
    p_pchk.add_argument("--summary", required=True)
    p_pchk.add_argument("--needs-user", "--needs-user", dest="needs_user", default="")
    p_pchk.add_argument("--agent", default="")

    # agents group
    p_ag = sub.add_parser("agents")
    ag_sub = p_ag.add_subparsers(dest="action", required=True)
    ag_sub.add_parser("list")

    # inbox / universal event ingest group (Teams, Slack, Discord, Granola, Fathom, Otter, webhooks, etc.)
    p_in = sub.add_parser("inbox")
    in_sub = p_in.add_subparsers(dest="action", required=True)
    p_ing = in_sub.add_parser("ingest")
    p_ing.add_argument("--title", required=True)
    p_ing.add_argument("--source", default="custom")
    p_ing.add_argument("--channel", default="")
    p_ing.add_argument("--external-id", default="")
    p_ing.add_argument("--body", default="")
    p_ing.add_argument("--person", default="")
    p_ing.add_argument("--client", default="")
    p_ing.add_argument("--url", default="")
    p_ing.add_argument("--priority", default="")
    p_ing.add_argument("--kind", default="task")
    p_ing.add_argument("--agent", default="")
    p_ing.add_argument("--draft", default="")
    p_ing.add_argument("--auto-work", action="store_true")

    # macbook / local bridge group
    p_mb = sub.add_parser("macbook")
    mb_sub = p_mb.add_subparsers(dest="action", required=True)
    p_sf = mb_sub.add_parser("send-file")
    p_sf.add_argument("--path", required=True)
    p_sf.add_argument("--page-id", default=None)
    p_sf.add_argument("--reveal", action="store_true")
    p_sf.add_argument("--open", dest="open_after", action="store_true")
    p_ct = mb_sub.add_parser("copy-text")
    p_ct.add_argument("--text", default=None)
    p_ct.add_argument("--file", default=None)
    p_ct.add_argument("--label", default="Copied from agent")
    p_ct.add_argument("--page-id", default=None)
    p_ack = mb_sub.add_parser("ack")
    p_ack.add_argument("action_id")
    p_ack.add_argument("--status", default="done")
    p_ack.add_argument("--dest", default=None)
    p_ack.add_argument("--error", default=None)

    ns = parser.parse_args(argv)

    if ns.group == "taskboard":
        if ns.action == "list":
            rows = tasks_db.list_tasks(
                status=ns.status,
                client=ns.client,
                query=ns.query,
                limit=ns.limit,
                include_archived=ns.all,
            )
            if ns.agent:
                needle = ns.agent.lower()
                rows = [
                    r for r in rows
                    if needle in (r.get("proposed_action") or "").lower()
                    or needle in (r.get("notes") or "").lower()
                    or needle in (r.get("origin") or "").lower()
                ]
            _print({"ok": True, "count": len(rows), "tasks": rows})
            return 0
        if ns.action == "get":
            row = tasks_db.get_task(ns.task_id)
            if not row:
                _print({"ok": False, "error": f"Task not found: {ns.task_id}"})
                return 1
            _print({"ok": True, "task": row})
            return 0
        if ns.action == "create":
            row = tasks_db.create_task(
                ns.title,
                status=ns.status,
                agent=ns.agent,
                proposed_action=ns.draft,
                notes=ns.notes,
                client=ns.client,
                priority=ns.priority,
                due=ns.due,
                kind=ns.kind,
            )
            _print({"ok": True, "task": row})
            return 0
        if ns.action == "update":
            row = tasks_db.update_task(
                ns.task_id,
                title=ns.title,
                status=ns.status,
                proposed_action=ns.draft,
                comment=ns.comment,
                agent=ns.agent,
                priority=ns.priority,
                due=ns.due,
            )
            _print({"ok": True, "task": row})
            return 0

    if ns.group == "projects":
        if ns.action == "list":
            _print({"ok": True, "projects": projects.list_projects()})
            return 0
        if ns.action == "get":
            p = projects.get_project(ns.ref)
            _print({"ok": p is not None, "project": p})
            return 0 if p else 1
        if ns.action == "create":
            p = projects.create_project(ns.name, summary=ns.summary, autonomy_level=ns.autonomy, lead_agent=ns.lead)
            _print({"ok": True, "project": p})
            return 0
        if ns.action == "add-goal":
            g = projects.add_goal(ns.ref, ns.title, target_date=ns.target_date, metric=ns.metric, next_step=ns.next_step)
            _print({"ok": True, "goal": g})
            return 0
        if ns.action == "checkin":
            c = projects.log_checkin(ns.ref, ns.summary, needs_user=ns.needs_user, agent=ns.agent)
            _print({"ok": True, "checkin": c})
            return 0

    if ns.group == "agents":
        if ns.action == "list":
            _print({"ok": True, "agents": agents.list_agents()})
            return 0

    if ns.group == "inbox":
        if ns.action == "ingest":
            res = connectors.ingest_event(
                {
                    "title": ns.title,
                    "source": ns.source,
                    "channel": ns.channel or ns.source,
                    "external_id": ns.external_id,
                    "body": ns.body,
                    "person": ns.person,
                    "client": ns.client,
                    "url": ns.url,
                    "priority": ns.priority,
                    "kind": ns.kind,
                    "agent": ns.agent,
                    "proposed_action": ns.draft,
                    "auto_work": ns.auto_work,
                },
                auto_spawn=ns.auto_work,
            )
            _print(res)
            return 0 if res.get("ok") else 1

    if ns.group == "macbook":
        if ns.action == "send-file":
            act = sessions.enqueue_local_action(
                "send_file",
                path=ns.path,
                page_id=ns.page_id,
                reveal=ns.reveal,
                open_after=ns.open_after,
            )
            _print({"ok": True, "action": act})
            return 0
        if ns.action == "copy-text":
            txt = ns.text
            if not txt and ns.file:
                with open(ns.file, "r", encoding="utf-8", errors="replace") as fh:
                    txt = fh.read()
            act = sessions.enqueue_local_action("copy_text", text=txt or "", label=ns.label, page_id=ns.page_id)
            _print({"ok": True, "action": act})
            return 0
        if ns.action == "ack":
            _print(sessions.ack_local_action(ns.action_id, status=ns.status, dest=ns.dest, error=ns.error))
            return 0

    return 1


if __name__ == "__main__":
    raise SystemExit(main())

