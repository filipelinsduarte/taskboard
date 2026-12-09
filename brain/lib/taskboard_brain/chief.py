"""Chief of Staff CLI (ask, chat, route) matching V2ChiefPanel.swift JSON contracts."""

from __future__ import annotations

import argparse
import json
import sys
import uuid
from pathlib import Path
from typing import Any

from . import agents, chat_runner, config, paths, tasks_db


def chat_log_file() -> Path:
    return paths.state_dir() / "chief-chat.jsonl"


def _append_chat(role: str, text: str, run_id: str | None = None, page_id: str | None = None) -> None:
    paths.ensure_layout()
    row = {
        "ts": config.now_iso(),
        "role": role,
        "text": text,
        "run_id": run_id,
        "page_id": page_id,
    }
    with chat_log_file().open("a", encoding="utf-8") as fh:
        fh.write(json.dumps(row, ensure_ascii=False) + "\n")


def load_chat(limit: int = 60) -> list[dict[str, Any]]:
    if not chat_log_file().exists():
        return []
    rows = []
    for line in chat_log_file().read_text(encoding="utf-8", errors="replace").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            rows.append(json.loads(line))
        except Exception:
            continue
    return rows[-max(1, min(limit, 500)):]


def _build_chief_prompt(user_text: str, page_id: str | None = None) -> str:
    cfg = config.load_config()
    parts = [
        f"You are {cfg.get('user_name', 'the user')}'s Chief of Staff inside TaskBoard.",
        "Respond concisely in plain, concrete language. Follow all Hard Rules (drafts only, never send externally without approval, verify facts).",
    ]
    for name in ("hard-rules.md", "profile.md", "LEARNED-PREFERENCES.md"):
        fp = paths.memory_dir() / name
        if fp.exists():
            txt = fp.read_text(encoding="utf-8", errors="replace").strip()
            if txt:
                parts.append(f"\n### {name}\n{txt[:3000]}")
    if page_id:
        task = tasks_db.get_task(page_id)
        if task:
            parts.append(
                f"\n### Open Task\nTitle: {task['title']}\nStatus: {task['status']}\n"
                f"Notes:\n{task.get('notes', '')[:2500]}\nDraft/Action:\n{task.get('proposed_action', '')[:2500]}"
            )
    parts.append(f"\n### User Request\n{user_text}")
    return "\n".join(parts)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="taskboard-chief")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_ask = sub.add_parser("ask")
    p_ask.add_argument("--text-stdin", action="store_true")
    p_ask.add_argument("--text", default="")
    p_ask.add_argument("--page-id", default=None)
    p_ask.add_argument("--json", action="store_true")
    p_ask.add_argument("--test", action="store_true")

    p_chat = sub.add_parser("chat")
    p_chat.add_argument("--json", action="store_true")
    p_chat.add_argument("--limit", type=int, default=60)

    p_route = sub.add_parser("route")
    p_route.add_argument("--text-stdin", action="store_true")
    p_route.add_argument("--text", default="")
    p_route.add_argument("--json", action="store_true")

    ns = parser.parse_args(argv)

    if ns.cmd == "chat":
        sys.stdout.write(json.dumps(load_chat(limit=ns.limit), ensure_ascii=False) + "\n")
        return 0

    raw_text = sys.stdin.read().strip() if getattr(ns, "text_stdin", False) else getattr(ns, "text", "").strip()
    if not raw_text:
        sys.stdout.write(json.dumps({"ok": False, "error": "Request text is empty"}) + "\n")
        return 1

    decision = agents.route_text(raw_text)
    if ns.cmd == "route":
        sys.stdout.write(json.dumps({"ok": True, "decision": decision}, ensure_ascii=False) + "\n")
        return 0

    run_id = f"run-{uuid.uuid4().hex[:8]}"
    page_id = getattr(ns, "page_id", None)
    _append_chat("user", raw_text, run_id=run_id, page_id=page_id)

    if getattr(ns, "test", False):
        reply = f"Test OK: routed to {decision['assigned_label']}."
        code = 0
    else:
        prompt = _build_chief_prompt(raw_text, page_id=page_id)
        code, reply, err = chat_runner.run_prompt(prompt, tier="fast", timeout=90)
        if code != 0 or not reply:
            reply = err or "No AI CLI responded. Run `taskboard-brain doctor` to check installed coding agents."

    _append_chat("chief", reply, run_id=run_id, page_id=page_id)
    out = {
        "ok": code == 0,
        "run_id": run_id,
        "page_id": page_id,
        "url": None,
        "reply": reply,
        "decision": decision,
        "error": None if code == 0 else reply,
    }
    sys.stdout.write(json.dumps(out, ensure_ascii=False) + "\n")
    return 0 if code == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())

