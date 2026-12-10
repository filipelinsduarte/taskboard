"""Universal tool-agnostic connector & ingestion bus.

Supports:
  1. Built-in Fireflies.ai GraphQL call transcript sync
  2. Built-in universal transcript drop-folder (~/.taskboard/inbox/transcripts/) for
     Granola, Fathom, Otter, Zoom, Microsoft Teams transcripts, MacWhisper, Krisp, etc.
  3. Built-in Gmail & Outlook inbox triage (reads snapshots exported by TaskBoard)
  4. Pluggable custom command connectors (~/.taskboard/config/connectors.json) for ANY tool
     (Microsoft Teams, Slack, Discord, Linear, Jira, GitHub, HubSpot, custom APIs, etc.)
  5. Universal `ingest_event()` API exposed via MCP (`inbox_ingest`) and CLI (`taskboard-tools inbox ingest`)
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess
import time
import urllib.request
from pathlib import Path
from typing import Any

from . import agents, chat_runner, config, paths, tasks_db


def connectors_config_file() -> Path:
    return paths.config_dir() / "connectors.json"


def seen_state_file() -> Path:
    return paths.state_dir() / "connector-seen.json"


def transcripts_inbox_dir() -> Path:
    return paths.inbox_dir() / "transcripts"


def default_connectors_config() -> dict[str, Any]:
    return {
        "version": 1,
        "built_in": {
            "fireflies": {
                "enabled": True,
                "lookback_hours": 48,
                "max_cards_per_call": 3,
                "notes": "Auto-active when a Fireflies API key is saved in TaskBoard Connections or ~/.taskboard/secrets/fireflies_api_key.",
            },
            "transcript_folder": {
                "enabled": True,
                "path": "",
                "extensions": [".md", ".txt", ".vtt", ".json"],
                "max_cards_per_file": 4,
                "notes": "Defaults to <TASKBOARD_HOME>/inbox/transcripts. Override path (e.g. ~/Documents/Granola) to watch any folder for Granola, Fathom, Otter, Zoom, Teams, MacWhisper, or Krisp transcripts.",
            },
            "email_inbox": {
                "enabled": False,
                "max_cards_per_sweep": 5,
                "notes": "Set enabled=true to auto-create reply cards from unanswered Gmail/Outlook inbox snapshots.",
            },
        },
        "custom": [],
    }


def ensure_connectors_config(force: bool = False) -> Path:
    paths.ensure_layout()
    transcripts_inbox_dir().mkdir(parents=True, exist_ok=True)
    target = connectors_config_file()
    if force or not target.exists():
        config.atomic_write_json(target, default_connectors_config())
    return target


def load_connectors_config() -> dict[str, Any]:
    ensure_connectors_config()
    base = default_connectors_config()
    loaded = config.read_json(connectors_config_file(), {})
    if isinstance(loaded, dict):
        if isinstance(loaded.get("built_in"), dict):
            for k, v in loaded["built_in"].items():
                if isinstance(v, dict):
                    merged = dict(base["built_in"].get(k, {}))
                    merged.update(v)
                    base["built_in"][k] = merged
        if isinstance(loaded.get("custom"), list):
            base["custom"] = loaded["custom"]
    return base


def save_connectors_config(doc: dict[str, Any]) -> None:
    config.atomic_write_json(connectors_config_file(), doc)


def _load_seen() -> dict[str, Any]:
    st = config.read_json(seen_state_file(), {"seen": {}})
    if not isinstance(st, dict) or not isinstance(st.get("seen"), dict):
        st = {"seen": {}}
    return st


def _save_seen(st: dict[str, Any]) -> None:
    seen = st.get("seen", {})
    if len(seen) > 2000:
        keys = list(seen.keys())[-1500:]
        st["seen"] = {k: seen[k] for k in keys}
    config.atomic_write_json(seen_state_file(), st)


def _title_tokens(text: str) -> set[str]:
    stop = {"with", "from", "that", "this", "into", "about", "review", "check", "send", "reply", "follow", "task"}
    return {w for w in re.findall(r"[a-z0-9]{4,}", (text or "").lower()) if w not in stop}


def _looks_duplicate(title: str, existing_titles: list[str]) -> bool:
    low = title.strip().lower()
    if not low:
        return True
    toks = _title_tokens(low)
    for et in existing_titles:
        et_low = et.strip().lower()
        if low == et_low:
            return True
        if toks:
            et_toks = _title_tokens(et_low)
            overlap = len(toks & et_toks)
            if overlap >= max(2, min(len(toks), len(et_toks)) - 1) and overlap / max(1, min(len(toks), len(et_toks))) >= 0.7:
                return True
    return False


def ingest_event(
    item: dict[str, Any],
    *,
    auto_spawn: bool = False,
    existing_titles: list[str] | None = None,
) -> dict[str, Any]:
    """Ingest a normalized event from ANY tool (Teams, Slack, Discord, Granola, Fathom, Fireflies, email, webhook) into TaskBoard."""
    title = config.no_em_dash(str(item.get("title") or "").strip())
    if not title:
        return {"ok": False, "error": "title is required"}

    source = str(item.get("source") or item.get("channel") or "connector").strip().lower()
    ext_id = str(item.get("external_id") or "").strip()
    dedupe_key = f"{source}:{ext_id}" if ext_id else f"{source}:{hashlib.sha256(title.lower().encode()).hexdigest()[:16]}"

    seen_doc = _load_seen()
    seen = seen_doc["seen"]
    if dedupe_key in seen:
        return {"ok": True, "duplicate": True, "dedupe_key": dedupe_key, "task_id": seen[dedupe_key].get("task_id")}

    open_titles = existing_titles if existing_titles is not None else [t["title"] for t in tasks_db.list_tasks(limit=120)]
    if _looks_duplicate(title, open_titles):
        seen[dedupe_key] = {"ts": config.now_iso(), "skipped": "similar_open_task"}
        _save_seen(seen_doc)
        return {"ok": True, "duplicate": True, "dedupe_key": dedupe_key}

    channel = str(item.get("channel") or source).strip()
    body = config.no_em_dash(str(item.get("body") or item.get("notes") or "")).strip()
    person = str(item.get("person") or item.get("sender") or "").strip() or None
    client = str(item.get("client") or "").strip() or None
    url = str(item.get("url") or item.get("source_url") or "").strip() or None
    priority = str(item.get("priority") or "").strip().lower() or None
    kind = str(item.get("kind") or "task").strip().lower()
    if kind not in ("task", "follow_up", "reminder", "alert"):
        kind = "follow_up" if channel in ("email", "gmail", "outlook", "slack", "teams", "microsoft teams", "discord") else "task"

    note_parts = [f"Source: {source} (Channel: {channel})"]
    if person:
        note_parts.append(f"From / Person: {person}")
    if url:
        note_parts.append(f"Link: {url}")
    if body:
        note_parts.append("")
        note_parts.append(body[:4000])

    agent_name = str(item.get("agent") or "").strip()
    if not agent_name:
        agent_name = agents.route_text(f"{title}\n{channel}\n{body}")["agent"]["name"]

    origin = "email" if source in ("gmail", "outlook", "email") else ("slack" if source == "slack" else "agent")
    created = tasks_db.create_task(
        title[:180],
        status=str(item.get("status") or "needs_me"),
        origin=origin,
        kind=kind,
        notes="\n".join(note_parts),
        proposed_action=config.no_em_dash(str(item.get("proposed_action") or item.get("draft") or "")),
        client=client,
        person=person,
        priority=priority,
        due=item.get("due"),
        source_url=url,
        agent=agent_name,
    )
    seen[dedupe_key] = {"ts": config.now_iso(), "task_id": created["id"], "title": created["title"]}
    _save_seen(seen_doc)
    if existing_titles is not None:
        existing_titles.append(created["title"])

    spawned = False
    if (auto_spawn or bool(item.get("auto_work"))) and os.environ.get("TASKBOARD_NO_SPAWN") != "1":
        from . import worker

        res = worker.spawn_worker_for_task(created["id"], agent_name=agent_name, reason=f"connector:{source}")
        spawned = bool(res.get("ok"))

    return {"ok": True, "duplicate": False, "task": created, "spawned": spawned}


# ---------- Built-in 1: Fireflies.ai Direct GraphQL ----------

def _get_fireflies_key() -> str | None:
    try:
        proc = subprocess.run(
            ["/usr/bin/security", "find-generic-password", "-s", "dev.taskboard.fireflies", "-a", "api-key", "-w"],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
        if proc.returncode == 0 and proc.stdout.strip():
            return proc.stdout.strip()
    except Exception:
        pass
    fp = paths.brain_home() / "secrets" / "fireflies_api_key"
    if fp.exists():
        val = fp.read_text(encoding="utf-8", errors="ignore").strip()
        if val:
            return val
    return None


def _extract_action_items_from_text(raw: str, user_name: str, max_items: int = 4) -> list[str]:
    """Extract bullet/checklist action items cleanly from Fireflies, Granola, Fathom, Otter, or Teams transcripts."""
    text = (raw or "").strip()
    if not text:
        return []
    first_name = (user_name or "").strip().split()[0].lower() if user_name else ""

    # 1. Speaker-grouped markdown (Fireflies style: **Speaker Name**\n- Action item)
    speaker_items: list[str] = []
    all_bullets: list[str] = []
    in_user = False
    saw_speaker_headers = False
    for line in text.splitlines():
        s = line.strip()
        if not s:
            continue
        if s.startswith("**") and s.endswith("**") and len(s) <= 80:
            saw_speaker_headers = True
            in_user = bool(first_name and first_name in s.lower())
            continue
        m_bullet = re.match(r"^(?:[-*•]|\d+[.)]|\[\s?\])\s+(.+)$", s)
        if m_bullet:
            cleaned = re.sub(r"\s*\(\d{1,2}:\d{2}\)\s*$", "", m_bullet.group(1)).strip()
            if len(cleaned) >= 10:
                all_bullets.append(cleaned)
                if in_user:
                    speaker_items.append(cleaned)
        elif in_user and len(s) >= 12 and not s.startswith("#"):
            cleaned = re.sub(r"\s*\(\d{1,2}:\d{2}\)\s*$", "", s).strip()
            speaker_items.append(cleaned)

    if speaker_items:
        return speaker_items[:max_items]

    # 2. Look specifically under an "Action Items" / "Next Steps" / "Follow-ups" heading if present
    action_section_items: list[str] = []
    in_action_section = False
    for line in text.splitlines():
        s = line.strip()
        if re.match(r"(?i)^#{1,4}\s*(action\s*items?|next\s*steps?|follow[- ]?ups?|todos?|tasks?)\b", s):
            in_action_section = True
            continue
        if in_action_section and s.startswith("#"):
            in_action_section = False
            continue
        if in_action_section:
            m_b = re.match(r"^(?:[-*•]|\d+[.)]|-\s*\[\s?\])\s+(.+)$", s)
            if m_b and len(m_b.group(1).strip()) >= 10:
                action_section_items.append(m_b.group(1).strip())
    if action_section_items:
        return action_section_items[:max_items]

    if not saw_speaker_headers and all_bullets:
        return all_bullets[:max_items]
    return []


def sync_fireflies(cfg_block: dict[str, Any], existing_titles: list[str]) -> dict[str, Any]:
    if not cfg_block.get("enabled", True):
        return {"enabled": False, "created": 0}
    api_key = _get_fireflies_key()
    if not api_key:
        return {"enabled": True, "connected": False, "created": 0}

    query = "{ transcripts(limit: 10) { id title date duration summary { short_summary action_items } } }"
    req = urllib.request.Request(
        "https://api.fireflies.ai/graphql",
        data=json.dumps({"query": query}).encode("utf-8"),
        headers={"Authorization": f"Bearer {api_key}", "Content-Type": "application/json", "User-Agent": "TaskBoard/2.0"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            payload = json.load(resp)
    except Exception as exc:
        return {"enabled": True, "connected": True, "created": 0, "error": str(exc)}

    transcripts = (payload.get("data") or {}).get("transcripts") or []
    user_name = str(config.load_config().get("user_name") or "")
    lookback_ms = float(cfg_block.get("lookback_hours", 48)) * 3600 * 1000.0
    cutoff_ms = time.time() * 1000.0 - lookback_ms
    max_per_call = int(cfg_block.get("max_cards_per_call", 3))

    created = 0
    for tr in transcripts:
        tid = str(tr.get("id") or "")
        if not tid:
            continue
        ts_ms = tr.get("date")
        if isinstance(ts_ms, (int, float)) and ts_ms < cutoff_ms:
            continue
        call_title = str(tr.get("title") or "Call").strip()
        summary_obj = tr.get("summary") or {}
        action_raw = str(summary_obj.get("action_items") or "")
        short_summary = str(summary_obj.get("short_summary") or "").strip()
        items = _extract_action_items_from_text(action_raw, user_name, max_items=max_per_call)
        for idx, action in enumerate(items):
            card_title = f"{call_title.split(':')[0][:36]}: {action[:110]}"
            res = ingest_event(
                {
                    "source": "fireflies",
                    "channel": "call_transcript",
                    "external_id": f"{tid}:{idx}",
                    "title": card_title,
                    "body": f"Action item: {action}\n\nCall: {call_title}\n" + (f"Summary: {short_summary}" if short_summary else ""),
                    "url": f"https://app.fireflies.ai/view/{tid}",
                    "kind": "task",
                },
                existing_titles=existing_titles,
            )
            if res.get("ok") and not res.get("duplicate"):
                created += 1

    return {"enabled": True, "connected": True, "checked": len(transcripts), "created": created}


# ---------- Built-in 2: Universal Transcript Drop-Folder (Granola, Fathom, Otter, Zoom, Teams, MacWhisper...) ----------

def sync_transcript_folder(cfg_block: dict[str, Any], existing_titles: list[str]) -> dict[str, Any]:
    if not cfg_block.get("enabled", True):
        return {"enabled": False, "created": 0}
    raw_dir = str(cfg_block.get("path") or "").strip()
    folder = Path(raw_dir).expanduser() if raw_dir else transcripts_inbox_dir()
    if not folder.exists() or not folder.is_dir():
        return {"enabled": True, "checked": 0, "created": 0}

    exts = {str(e).lower() for e in (cfg_block.get("extensions") or [".md", ".txt", ".vtt", ".json"])}
    max_per_file = int(cfg_block.get("max_cards_per_file", 4))
    user_name = str(config.load_config().get("user_name") or "")
    seen_doc = _load_seen()
    seen = seen_doc["seen"]

    checked = 0
    created = 0
    for fp in sorted(folder.iterdir()):
        if not fp.is_file() or fp.name.startswith(".") or fp.suffix.lower() not in exts:
            continue
        file_key = f"transcript_file:{fp.name}:{int(fp.stat().st_mtime)}"
        if file_key in seen:
            continue
        checked += 1
        raw_text = fp.read_text(encoding="utf-8", errors="replace").strip()
        if not raw_text:
            continue

        call_title = fp.stem.replace("-", " ").replace("_", " ").strip() or "Meeting Transcript"
        source_url = None
        action_items: list[str] = []

        if fp.suffix.lower() == ".json":
            try:
                obj = json.loads(raw_text)
                if isinstance(obj, dict):
                    call_title = str(obj.get("title") or obj.get("meeting_title") or call_title)
                    source_url = obj.get("url") or obj.get("recording_url")
                    raw_actions = obj.get("action_items") or obj.get("tasks") or []
                    if isinstance(raw_actions, list):
                        action_items = [str(x).strip() for x in raw_actions if str(x).strip()][:max_per_file]
                    elif isinstance(raw_actions, str):
                        action_items = _extract_action_items_from_text(raw_actions, user_name, max_items=max_per_file)
                    if not action_items:
                        body_txt = str(obj.get("summary") or obj.get("notes") or obj.get("transcript") or "")
                        action_items = _extract_action_items_from_text(body_txt, user_name, max_items=max_per_file)
            except Exception:
                pass
        else:
            action_items = _extract_action_items_from_text(raw_text, user_name, max_items=max_per_file)

        # If unstructured transcript with no explicit action list, create one reviewable follow-up card
        if not action_items:
            action_items = [f"Review transcript and draft follow-up notes for {call_title}"]

        for idx, action in enumerate(action_items[:max_per_file]):
            card_title = f"{call_title[:40]}: {action[:110]}" if call_title.lower() not in action.lower() else action[:140]
            res = ingest_event(
                {
                    "source": "transcript",
                    "channel": "call_transcript",
                    "external_id": f"{file_key}:{idx}",
                    "title": card_title,
                    "body": f"From transcript file: {fp.name}\n\nAction item: {action}\n\nExcerpt:\n{raw_text[:1800]}",
                    "url": source_url,
                    "kind": "task",
                },
                existing_titles=existing_titles,
            )
            if res.get("ok") and not res.get("duplicate"):
                created += 1

        seen_doc = _load_seen()
        seen_doc["seen"][file_key] = {"ts": config.now_iso(), "file": fp.name}
        _save_seen(seen_doc)

    return {"enabled": True, "checked": checked, "created": created}


# ---------- Built-in 3: Email Inbox Triage (Gmail + Outlook Snapshots) ----------

def sync_email_inbox(cfg_block: dict[str, Any], existing_titles: list[str]) -> dict[str, Any]:
    global_opt_in = bool(config.load_config().get("autopilot", {}).get("auto_create_from_email_inbox", False))
    if not (cfg_block.get("enabled", False) or global_opt_in):
        return {"enabled": False, "created": 0}

    max_cards = int(cfg_block.get("max_cards_per_sweep", 5))
    created = 0
    checked = 0
    for source_name, fname in (("gmail", "recent-gmail-inbox.json"), ("outlook", "recent-outlook-inbox.json")):
        fp = paths.taskos_support_dir() / fname
        if not fp.exists():
            continue
        snap = config.read_json(fp, {})
        msgs = snap.get("messages") if isinstance(snap, dict) else []
        if not isinstance(msgs, list):
            continue
        for m in msgs:
            if created >= max_cards:
                break
            if not isinstance(m, dict):
                continue
            checked += 1
            sender = str(m.get("from") or "").strip()
            low_sender = sender.lower()
            if any(tok in low_sender for tok in ("noreply", "no-reply", "donotreply", "mailer-daemon", "notifications@", "calendar-notification")):
                continue
            subj = str(m.get("subject") or "").strip()
            snippet = str(m.get("snippet") or "").strip()
            tid = str(m.get("threadID") or m.get("threadId") or m.get("id") or "").strip()
            if not subj or not tid:
                continue
            res = ingest_event(
                {
                    "source": source_name,
                    "channel": "email",
                    "external_id": tid,
                    "title": f"Reply to {sender.split('<')[0].strip() or sender}: {subj[:85]}",
                    "body": f"From: {sender}\nSubject: {subj}\nThread ID: {tid}\n\nSnippet:\n{snippet}",
                    "person": sender,
                    "kind": "follow_up",
                },
                existing_titles=existing_titles,
            )
            if res.get("ok") and not res.get("duplicate"):
                created += 1

    return {"enabled": True, "checked": checked, "created": created}


# ---------- Built-in 4: Pluggable Custom Command Connectors (Teams, Slack, Discord, Granola API, Linear, Jira, etc.) ----------

def _run_custom_connector(conn: dict[str, Any], existing_titles: list[str]) -> dict[str, Any]:
    cid = str(conn.get("id") or conn.get("name") or "custom")
    if not conn.get("enabled", True):
        return {"id": cid, "enabled": False, "created": 0}
    raw_cmd = conn.get("command")
    if isinstance(raw_cmd, str):
        cmd = [os.path.expanduser(raw_cmd)]
    elif isinstance(raw_cmd, list) and raw_cmd:
        cmd = [os.path.expanduser(str(x)) for x in raw_cmd]
    else:
        return {"id": cid, "enabled": True, "created": 0, "error": "missing command"}

    timeout = int(conn.get("timeout_seconds", 30))
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=max(5, timeout), check=False)
    except Exception as exc:
        return {"id": cid, "enabled": True, "created": 0, "error": str(exc)}

    if proc.returncode != 0:
        return {"id": cid, "enabled": True, "created": 0, "error": (proc.stderr or f"exit {proc.returncode}")[:200]}

    try:
        parsed = json.loads(proc.stdout or "[]")
    except Exception as exc:
        return {"id": cid, "enabled": True, "created": 0, "error": f"invalid JSON stdout: {exc}"}

    items = parsed.get("items") if isinstance(parsed, dict) else parsed
    if not isinstance(items, list):
        return {"id": cid, "enabled": True, "created": 0, "error": "connector output must be a JSON array or {\"items\": [...]}"}

    created = 0
    for raw_item in items:
        if not isinstance(raw_item, dict):
            continue
        merged = dict(raw_item)
        merged.setdefault("source", cid)
        merged.setdefault("channel", conn.get("kind") or cid)
        if conn.get("default_agent") and not merged.get("agent"):
            merged["agent"] = conn["default_agent"]
        if conn.get("auto_work") and "auto_work" not in merged:
            merged["auto_work"] = True
        res = ingest_event(merged, existing_titles=existing_titles)
        if res.get("ok") and not res.get("duplicate"):
            created += 1

    return {"id": cid, "enabled": True, "checked": len(items), "created": created}


def sync_all() -> dict[str, Any]:
    doc = load_connectors_config()
    existing_titles = [t["title"] for t in tasks_db.list_tasks(limit=150)]
    built_in = doc.get("built_in") or {}

    results: dict[str, Any] = {}
    results["fireflies"] = sync_fireflies(built_in.get("fireflies") or {}, existing_titles)
    results["transcript_folder"] = sync_transcript_folder(built_in.get("transcript_folder") or {}, existing_titles)
    results["email_inbox"] = sync_email_inbox(built_in.get("email_inbox") or {}, existing_titles)

    custom_results: list[dict[str, Any]] = []
    for conn in doc.get("custom") or []:
        if isinstance(conn, dict):
            custom_results.append(_run_custom_connector(conn, existing_titles))
    if custom_results:
        results["custom"] = custom_results

    total_created = (
        int(results["fireflies"].get("created", 0))
        + int(results["transcript_folder"].get("created", 0))
        + int(results["email_inbox"].get("created", 0))
        + sum(int(c.get("created", 0)) for c in custom_results)
    )
    return {"ok": True, "created": total_created, "sources": results}


def list_connectors() -> dict[str, Any]:
    return {"ok": True, "config_path": str(connectors_config_file()), "connectors": load_connectors_config()}


def add_custom_connector(
    connector_id: str,
    name: str,
    command: list[str],
    *,
    kind: str = "messaging",
    enabled: bool = True,
    auto_work: bool = True,
    default_agent: str = "Operations & Comms",
    timeout_seconds: int = 30,
    notes: str = "",
) -> dict[str, Any]:
    doc = load_connectors_config()
    cid = re.sub(r"[^a-z0-9_-]+", "-", connector_id.strip().lower()).strip("-") or "custom"
    entry = {
        "id": cid,
        "name": name.strip() or cid,
        "kind": kind.strip() or "messaging",
        "enabled": bool(enabled),
        "command": command,
        "timeout_seconds": int(timeout_seconds),
        "auto_work": bool(auto_work),
        "default_agent": default_agent.strip() or "Operations & Comms",
        "notes": notes.strip(),
    }
    custom = [c for c in (doc.get("custom") or []) if isinstance(c, dict) and c.get("id") != cid]
    custom.append(entry)
    doc["custom"] = custom
    save_connectors_config(doc)
    return {"ok": True, "connector": entry}


def set_connector_enabled(connector_id: str, enabled: bool) -> dict[str, Any]:
    doc = load_connectors_config()
    cid = connector_id.strip().lower()
    if cid in doc.get("built_in", {}):
        doc["built_in"][cid]["enabled"] = bool(enabled)
        save_connectors_config(doc)
        return {"ok": True, "id": cid, "enabled": bool(enabled)}
    for c in doc.get("custom") or []:
        if isinstance(c, dict) and str(c.get("id", "")).lower() == cid:
            c["enabled"] = bool(enabled)
            save_connectors_config(doc)
            return {"ok": True, "id": cid, "enabled": bool(enabled)}
    return {"ok": False, "error": f"Connector not found: {connector_id}"}


def remove_custom_connector(connector_id: str) -> dict[str, Any]:
    doc = load_connectors_config()
    cid = connector_id.strip().lower()
    before = len(doc.get("custom") or [])
    doc["custom"] = [c for c in (doc.get("custom") or []) if not (isinstance(c, dict) and str(c.get("id", "")).lower() == cid)]
    save_connectors_config(doc)
    return {"ok": True, "removed": before - len(doc["custom"]), "id": cid}
