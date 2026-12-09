"""Learning questions, taught rules, and LEARNED-PREFERENCES.md compilation."""

from __future__ import annotations

import uuid
from pathlib import Path
from typing import Any

from . import config, paths


def state_file() -> Path:
    return paths.state_dir() / "learning.json"


def learned_md_file() -> Path:
    return paths.memory_dir() / "LEARNED-PREFERENCES.md"


STARTER_QUESTIONS: list[dict[str, Any]] = [
    {
        "id": "q-starter-tone",
        "category": "Writing Voice",
        "kind": "multiple_choice",
        "source_agent": "Chief of Staff",
        "source_task": "Initial setup",
        "question": "How should your agents write email and Slack drafts by default?",
        "why_it_matters": "Every outbound draft across TaskBoard will match this voice automatically.",
        "options": [
            "Short, plain, direct (3 to 5 lines max)",
            "Warm and conversational with brief context",
            "Structured with concise bullet points",
            "Formal and polished"
        ],
        "allow_custom": True,
        "status": "pending",
        "answer": None,
        "answer_note": None,
        "answered_at": None,
        "created_at": None,
    },
    {
        "id": "q-starter-autonomy",
        "category": "Workflow",
        "kind": "multiple_choice",
        "source_agent": "Chief of Staff",
        "source_task": "Initial setup",
        "question": "When an agent spots a follow-up or bug while researching, what should it do?",
        "why_it_matters": "Sets how proactive your background agents are across Projects.",
        "options": [
            "Draft the reply or fix on a branch and put it in Agent review",
            "Create a task in Needs me and wait before working on it",
            "Ask me a quick question in Learning before creating extra tasks"
        ],
        "allow_custom": True,
        "status": "pending",
        "answer": None,
        "answer_note": None,
        "answered_at": None,
        "created_at": None,
    },
    {
        "id": "q-starter-summaries",
        "category": "Deliverables",
        "kind": "multiple_choice",
        "source_agent": "Research Analyst",
        "source_task": "Initial setup",
        "question": "How do you like research reports and agent updates formatted?",
        "why_it_matters": "Controls how agents structure summaries on cards and deliverables.",
        "options": [
            "Bottom-line recommendation first, then 3 short bullets of proof",
            "Side-by-side comparison table with pros, cons, and links",
            "Deep detailed memo with full citations"
        ],
        "allow_custom": True,
        "status": "pending",
        "answer": None,
        "answer_note": None,
        "answered_at": None,
        "created_at": None,
    },
]

EXTRA_QUESTION_POOL: list[dict[str, Any]] = [
    {
        "category": "Scheduling",
        "question": "When someone asks to meet, should agents propose specific time slots or send a booking link?",
        "why_it_matters": "Saves back-and-forth when drafting meeting replies.",
        "options": [
            "Propose 2 to 3 specific slots in my timezone",
            "Share my scheduling link",
            "Offer 2 slots plus my scheduling link"
        ],
    },
    {
        "category": "Code Reviews",
        "question": "What matters most when your Software Engineer agent reviews a PR or builds a feature?",
        "why_it_matters": "Guides engineering trade-offs across Claude Code, Codex, and other connected coding agents.",
        "options": [
            "Smallest clean diff with solid tests first",
            "Ship fast with a working localhost preview I can click through",
            "Strict architecture and zero technical debt"
        ],
    },
    {
        "category": "Slack Comms",
        "question": "How should Slack reply drafts differ from email drafts?",
        "why_it_matters": "Keeps Slack replies natural instead of sounding like formal emails.",
        "options": [
            "1 to 2 casual sentences, no greeting/sign-off needed",
            "Short bullets with clear next step and owner",
            "Match whoever messaged me"
        ],
    },
]


def _default_state() -> dict[str, Any]:
    ts = config.now_iso()
    qs = []
    for item in STARTER_QUESTIONS:
        q = dict(item)
        q["created_at"] = ts
        qs.append(q)
    return {
        "updated_at": ts,
        "questions": qs,
        "rules": [],
    }


def ensure_starter_questions(force: bool = False) -> None:
    if force or not state_file().exists():
        st = _default_state()
        config.atomic_write_json(state_file(), st)
        compile_markdown(st)


def load_state() -> dict[str, Any]:
    ensure_starter_questions()
    st = config.read_json(state_file(), _default_state())
    if not isinstance(st, dict):
        st = _default_state()
    st.setdefault("questions", [])
    st.setdefault("rules", [])
    st.setdefault("updated_at", config.now_iso())
    return st


def compile_markdown(st: dict[str, Any]) -> str:
    lines = [
        "# Learned Preferences & Rules",
        "",
        "Auto-compiled from TaskBoard Learning answers and taught rules. Every connected agent inherits these automatically.",
        "",
    ]
    rules = st.get("rules") or []
    if rules:
        lines.append("## Taught Rules")
        for r in rules:
            cat = r.get("category", "preference")
            text = r.get("text", "").strip()
            if text:
                lines.append(f"- **[{cat}]** {text}")
        lines.append("")

    answered = [q for q in (st.get("questions") or []) if q.get("status") == "answered" and q.get("answer")]
    if answered:
        lines.append("## Answered Preferences")
        for q in answered:
            note = f" ({q['answer_note']})" if q.get("answer_note") else ""
            lines.append(f"- **{q.get('category', 'General')}**: {q.get('question', '')} -> **{q.get('answer')}**{note}")
        lines.append("")

    md = "\n".join(lines).strip() + "\n"
    config.atomic_write_text(learned_md_file(), md)
    return md


def build_payload(st: dict[str, Any] | None = None) -> dict[str, Any]:
    st = st or load_state()
    qs = st.get("questions") or []
    pending = sum(1 for q in qs if q.get("status") == "pending")
    answered = sum(1 for q in qs if q.get("status") == "answered")
    skipped = sum(1 for q in qs if q.get("status") == "skipped")
    rules = st.get("rules") or []
    md = compile_markdown(st)
    return {
        "ok": True,
        "updated_at": st.get("updated_at") or config.now_iso(),
        "counts": {
            "pending": pending,
            "answered": answered,
            "skipped": skipped,
            "total": len(qs),
            "core_rules": len(rules),
        },
        "questions": qs,
        "learned_preferences_markdown": md,
    }


def answer_question(question_id: str, answer: str, detail: str = "") -> dict[str, Any]:
    st = load_state()
    ts = config.now_iso()
    matched = False
    for q in st["questions"]:
        if q.get("id") == question_id:
            q["status"] = "answered"
            q["answer"] = answer.strip()
            q["answer_note"] = detail.strip() or None
            q["answered_at"] = ts
            matched = True
            break
    if not matched:
        return {"ok": False, "error": f"Question not found: {question_id}"}
    st["updated_at"] = ts
    config.atomic_write_json(state_file(), st)
    return {"ok": True, "payload": build_payload(st)}


def skip_question(question_id: str) -> dict[str, Any]:
    st = load_state()
    ts = config.now_iso()
    for q in st["questions"]:
        if q.get("id") == question_id:
            q["status"] = "skipped"
            break
    st["updated_at"] = ts
    config.atomic_write_json(state_file(), st)
    return {"ok": True, "payload": build_payload(st)}


def record_rule(text: str, kind: str = "preference") -> dict[str, Any]:
    st = load_state()
    ts = config.now_iso()
    clean = text.strip()
    if not clean:
        return {"ok": False, "error": "Rule text cannot be empty"}
    st["rules"].append({
        "id": f"rule-{uuid.uuid4().hex[:8]}",
        "category": kind.strip() or "preference",
        "text": clean,
        "created_at": ts,
    })
    st["updated_at"] = ts
    config.atomic_write_json(state_file(), st)
    return {"ok": True, "payload": build_payload(st)}


def add_question(
    question: str,
    *,
    category: str = "General",
    why_it_matters: str = "",
    options: list[str] | None = None,
    source_agent: str = "Chief of Staff",
    source_task: str = "",
) -> dict[str, Any]:
    st = load_state()
    ts = config.now_iso()
    opts = [o.strip() for o in (options or []) if o.strip()]
    item = {
        "id": f"q-{uuid.uuid4().hex[:8]}",
        "category": category.strip() or "General",
        "kind": "multiple_choice" if opts else "open_text",
        "source_agent": source_agent.strip() or "Chief of Staff",
        "source_task": source_task.strip(),
        "question": question.strip(),
        "why_it_matters": why_it_matters.strip(),
        "options": opts,
        "allow_custom": True,
        "status": "pending",
        "answer": None,
        "answer_note": None,
        "answered_at": None,
        "created_at": ts,
    }
    st["questions"].insert(0, item)
    st["updated_at"] = ts
    config.atomic_write_json(state_file(), st)
    return {"ok": True, "question": item, "payload": build_payload(st)}


def generate_questions(count: int = 3) -> dict[str, Any]:
    st = load_state()
    existing_texts = {q.get("question", "").strip().lower() for q in st["questions"]}
    added = 0
    ts = config.now_iso()
    for tmpl in EXTRA_QUESTION_POOL:
        if added >= count:
            break
        if tmpl["question"].strip().lower() in existing_texts:
            continue
        st["questions"].append({
            "id": f"q-{uuid.uuid4().hex[:8]}",
            "category": tmpl["category"],
            "kind": "multiple_choice",
            "source_agent": "Chief of Staff",
            "source_task": "Brain calibration",
            "question": tmpl["question"],
            "why_it_matters": tmpl["why_it_matters"],
            "options": list(tmpl["options"]),
            "allow_custom": True,
            "status": "pending",
            "answer": None,
            "answer_note": None,
            "answered_at": None,
            "created_at": ts,
        })
        existing_texts.add(tmpl["question"].strip().lower())
        added += 1
    st["updated_at"] = ts
    config.atomic_write_json(state_file(), st)
    return {"ok": True, "added_count": added, "payload": build_payload(st)}
