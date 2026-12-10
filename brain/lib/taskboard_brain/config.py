"""Configuration, starter templates, and installed AI CLI discovery."""

from __future__ import annotations

import json
import os
import shutil
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from . import paths


def now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def today_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%d")


def no_em_dash(text: str) -> str:
    return (text or "").replace("\u2014", " - ").replace("\u2013", "-")


def atomic_write_text(target: Path, text: str, mode: int = 0o600) -> None:
    target.parent.mkdir(parents=True, exist_ok=True)
    tmp = target.parent / f".{target.name}.tmp.{os.getpid()}"
    tmp.write_text(text, encoding="utf-8")
    try:
        os.chmod(tmp, mode)
    except OSError:
        pass
    os.replace(tmp, target)


def atomic_write_json(target: Path, payload: Any, mode: int = 0o600) -> None:
    atomic_write_text(target, json.dumps(payload, indent=2, ensure_ascii=False) + "\n", mode=mode)


def read_json(target: Path, default: Any) -> Any:
    if not target.exists():
        return default
    try:
        return json.loads(target.read_text(encoding="utf-8"))
    except Exception:
        return default


def default_config() -> dict[str, Any]:
    user = os.environ.get("USER") or "User"
    display = user.replace(".", " ").replace("_", " ").replace("-", " ").title()
    return {
        "version": 2,
        "user_name": display,
        "email_signoff": f"Thanks,\n{display}",
        "writing_rules": [
            "Use plain, concise, human language.",
            "Drafts only: never send emails, Slack messages, Teams messages, or external actions without explicit approval.",
            "Never invent facts, names, links, or numbers.",
        ],
        "default_provider": "auto",
        "providers": {
            "claude": {
                "command": "claude",
                "enabled": True,
                "worker_allowed_tools": [
                    "Read",
                    "Write",
                    "Edit",
                    "Glob",
                    "Grep",
                    "WebSearch",
                    "WebFetch",
                    "Bash(taskboard-tools *)",
                    "Bash(taskboard-brain *)",
                    "Bash(taskos *)",
                    "mcp__*",
                ],
            },
            "codex": {"command": "codex", "enabled": True},
            "agy": {"command": "agy", "enabled": True},
            "gemini": {"command": "gemini", "enabled": True},
            "opencode": {"command": "opencode", "enabled": True},
            "cursor": {"command": "agent", "enabled": True},
            "ollama": {"command": "ollama", "model": "llama3.2", "enabled": False},
            "custom": {"command": "", "args": [], "prompt_via": "stdin", "enabled": False},
        },
        "autopilot": {
            "enabled": True,
            "interval_seconds": 180,
            "max_concurrent": 2,
            "max_runs_per_day": 25,
            "max_proactive_per_day": 3,
            "max_review_wip": 20,
            "task_cooldown_seconds": 21600,
            "proactive_cooldown_seconds": 28800,
            "worker_timeout_seconds": 300,
            "auto_create_from_email_inbox": False,
            "auto_create_from_transcripts": True,
            "notify_macos": True,
            "unsafe_patterns": [
                r"\bdeploy\b.*\b(prod|production|live)\b",
                r"\bpublish\b.*\b(live|production|site|blog|cms)\b",
                r"\bstripe\b.*\b(charge|refund|void|invoice|cancel|subscri)\b",
                r"\b(charge|refund|void|cancel)\b.*\bstripe\b",
                r"\b(delete|trash|purge|drop)\b.*\b(database|prod|production|account|gmail|inbox)\b",
            ],
        },
        "remote": {
            "enabled": False,
            "host": "",
            "user": "",
            "tailscale_ip": "",
            "tailscale_dns": "",
            "brain_home": "~/.taskboard",
        },
    }


def config_path() -> Path:
    return paths.brain_home() / "config.json"


def _deep_merge(base: dict[str, Any], override: dict[str, Any]) -> dict[str, Any]:
    merged = dict(base)
    for k, v in override.items():
        if isinstance(v, dict) and isinstance(merged.get(k), dict):
            merged[k] = _deep_merge(merged[k], v)
        else:
            merged[k] = v
    return merged


def load_config() -> dict[str, Any]:
    base = default_config()
    loaded = read_json(config_path(), {})
    if isinstance(loaded, dict):
        return _deep_merge(base, loaded)
    return base


def save_config(cfg: dict[str, Any]) -> None:
    atomic_write_json(config_path(), cfg)


def find_cli(name: str) -> str | None:
    if not name:
        return None
    if os.path.isabs(name) and os.access(name, os.X_OK):
        return name
    extra_dirs = [
        str(Path.home() / ".local" / "bin"),
        str(Path.home() / ".npm-global" / "bin"),
        "/opt/homebrew/bin",
        "/usr/local/bin",
        str(Path.home() / ".cargo" / "bin"),
        str(Path.home() / ".opencode" / "bin"),
        str(Path.home() / ".cursor" / "bin"),
    ]
    search_path = os.pathsep.join(extra_dirs + [os.environ.get("PATH", "")])
    return shutil.which(name, path=search_path)


PROVIDER_ORDER = ("claude", "codex", "agy", "gemini", "opencode", "cursor", "ollama", "custom")


def detect_installed_providers(cfg: dict[str, Any] | None = None) -> dict[str, dict[str, Any]]:
    cfg = cfg or load_config()
    providers = cfg.get("providers", {})
    found: dict[str, dict[str, Any]] = {}
    for key in PROVIDER_ORDER:
        spec = providers.get(key, {}) if isinstance(providers, dict) else {}
        default_cmd = "" if key == "custom" else ("agent" if key == "cursor" else key)
        cmd = str(spec.get("command") or default_cmd).strip()
        resolved = find_cli(cmd) if cmd else None
        if not resolved and key == "cursor":
            resolved = find_cli("cursor-agent")
        found[key] = {
            "enabled": bool(spec.get("enabled", key not in ("ollama", "custom"))),
            "command": cmd,
            "path": resolved,
            "installed": resolved is not None,
        }
    return found


DEFAULT_HARD_RULES = """# Hard Rules

1. **Drafts only:** Never send emails, Slack messages, Teams messages, DMs, or public posts without explicit approval.
2. **No irreversible actions:** Never make payments, delete files, push to production, or merge PRs without asking first.
3. **Verify facts:** Never invent names, numbers, quotes, links, or status claims. Flag missing details instead of guessing.
4. **Protect secrets:** Never print or commit API keys, OAuth tokens, passwords, or private credentials.
5. **Latest version only:** When a newer build, preview, or report replaces an older one, surface only the latest version.
"""


def default_profile_md(user_name: str, signoff: str) -> str:
    return f"""# User Profile

- **Name:** {user_name}
- **Email sign-off:**
```
{signoff}
```

## Communication Style
- Plain, concise, concrete language.
- No filler or robotic phrasing.
- Surface actionable options when a decision is needed.
"""


def init_brain(user_name: str | None = None, email_signoff: str | None = None, force: bool = False) -> dict[str, Any]:
    """Initialize ~/.taskboard and starter templates without clobbering existing user files."""
    paths.ensure_layout()
    cfg = load_config()
    if user_name:
        cfg["user_name"] = user_name.strip()
        if not email_signoff:
            cfg["email_signoff"] = f"Thanks,\n{cfg['user_name']}"
    if email_signoff:
        cfg["email_signoff"] = email_signoff.strip()

    if force or not config_path().exists():
        save_config(cfg)

    profile_file = paths.memory_dir() / "profile.md"
    if force or not profile_file.exists():
        atomic_write_text(profile_file, default_profile_md(cfg["user_name"], cfg["email_signoff"]))

    rules_file = paths.memory_dir() / "hard-rules.md"
    if force or not rules_file.exists():
        atomic_write_text(rules_file, DEFAULT_HARD_RULES)

    learned_file = paths.memory_dir() / "LEARNED-PREFERENCES.md"
    if force or not learned_file.exists():
        atomic_write_text(
            learned_file,
            "# Learned Preferences\n\nRules and preferences learned from TaskBoard Learning, Taste Lab, Founder Lab, and chats appear here automatically.\n",
        )

    from . import agents as agents_mod
    from . import connectors as connectors_mod
    from . import learning as learning_mod
    from . import projects as projects_mod
    from . import tasks_db

    tasks_db.ensure_schema()
    agents_mod.ensure_starter_agents(force=force)
    projects_mod.ensure_starter_projects(force=force)
    learning_mod.ensure_starter_questions(force=force)
    connectors_mod.ensure_connectors_config(force=force)

    return {
        "ok": True,
        "brain_home": str(paths.brain_home()),
        "tasks_db": str(paths.tasks_db_path()),
        "user_name": cfg["user_name"],
        "providers": detect_installed_providers(cfg),
    }
