#!/usr/bin/env python3
"""Auto-detect installed AI coding agents on macOS and connect them to TaskBoard via MCP + hooks.

Supports:
  - Claude Code (~/.claude.json MCP + ~/.claude/settings.json session hooks)
  - OpenAI Codex (~/.codex/config.toml MCP + notify hook)
  - Cursor (~/.cursor/mcp.json MCP)
  - Windsurf (~/.codeium/windsurf/mcp_config.json MCP)
  - Antigravity (~/.gemini/config/mcp_config.json MCP)
  - Gemini CLI (~/.gemini/settings.json MCP)
  - OpenCode (~/.config/opencode/opencode.json MCP)
  - Ollama (detects local models)

Safe by default: creates timestamped backups before modifying any config file and supports --dry-run.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import time
from pathlib import Path
from typing import Any

HOME = Path.home()
REPO_DIR = Path(__file__).resolve().parent.parent


def safe_exists(path: Path) -> bool:
    try:
        return path.exists()
    except OSError:
        return False


def resolve_bin(name: str) -> str:
    candidates = [
        HOME / ".local" / "bin" / name,
        HOME / ".taskboard" / "bin" / name,
        REPO_DIR / "brain" / "bin" / name,
    ]
    for c in candidates:
        if safe_exists(c) and os.access(c, os.X_OK):
            return str(c)
    return str(REPO_DIR / "brain" / "bin" / name)


def which_any(names: list[str]) -> str | None:
    extra = [
        str(HOME / ".local" / "bin"),
        "/opt/homebrew/bin",
        "/usr/local/bin",
        str(HOME / ".npm-global" / "bin"),
        str(HOME / ".opencode" / "bin"),
    ]
    search = os.pathsep.join(extra + [os.environ.get("PATH", "")])
    for n in names:
        hit = shutil.which(n, path=search)
        if hit:
            return hit
    return None


def backup_file(path: Path) -> Path | None:
    if not safe_exists(path):
        return None
    stamp = time.strftime("%Y%m%d-%H%M%S")
    dst = path.parent / f"{path.name}.bak-{stamp}"
    shutil.copy2(path, dst)
    return dst


def write_json_atomic(path: Path, data: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.parent / f".{path.name}.tmp.{os.getpid()}"
    tmp.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    os.replace(tmp, path)


def read_json_dict(path: Path) -> dict[str, Any]:
    if not safe_exists(path):
        return {}
    try:
        obj = json.loads(path.read_text(encoding="utf-8"))
        return obj if isinstance(obj, dict) else {}
    except Exception:
        return {}


def connect_claude(mcp_bin: str, taskos_bin: str, dry_run: bool) -> dict[str, Any]:
    installed = bool(which_any(["claude"]) or safe_exists(HOME / ".claude") or safe_exists(HOME / ".claude.json"))
    if not installed:
        return {"agent": "claude", "detected": False, "action": "skipped (not installed)"}

    claude_json = HOME / ".claude.json"
    data = read_json_dict(claude_json)
    servers = data.setdefault("mcpServers", {})
    if not isinstance(servers, dict):
        servers = {}
        data["mcpServers"] = servers
    servers["taskboard"] = {
        "type": "stdio",
        "command": mcp_bin,
        "args": [],
    }

    settings_path = HOME / ".claude" / "settings.json"
    settings = read_json_dict(settings_path)
    hooks = settings.setdefault("hooks", {})
    if isinstance(hooks, dict) and Path(taskos_bin).exists():
        hook_cmd = f"{taskos_bin} session-event --tool claude --hook"
        for event_name in ("SessionStart", "UserPromptSubmit", "Stop"):
            entries = hooks.setdefault(event_name, [])
            if isinstance(entries, list):
                already = any(
                    isinstance(e, dict)
                    and any(
                        isinstance(h, dict) and h.get("command") == hook_cmd
                        for h in (e.get("hooks") or [])
                    )
                    for e in entries
                )
                if not already:
                    entries.append({"hooks": [{"type": "command", "command": hook_cmd}]})

    if not dry_run:
        backup_file(claude_json)
        write_json_atomic(claude_json, data)
        if Path(taskos_bin).exists():
            backup_file(settings_path)
            write_json_atomic(settings_path, settings)

    return {
        "agent": "claude",
        "detected": True,
        "action": "dry-run" if dry_run else "connected MCP + session hooks",
        "files": [str(claude_json), str(settings_path)],
    }


def connect_codex(mcp_bin: str, dry_run: bool) -> dict[str, Any]:
    installed = bool(which_any(["codex"]) or safe_exists(HOME / ".codex"))
    if not installed:
        return {"agent": "codex", "detected": False, "action": "skipped (not installed)"}

    cfg_path = HOME / ".codex" / "config.toml"
    try:
        existing = cfg_path.read_text(encoding="utf-8") if safe_exists(cfg_path) else ""
    except OSError:
        existing = ""
    block_header = "[mcp_servers.taskboard]"
    if block_header not in existing:
        addition = f'\n{block_header}\ncommand = "{mcp_bin}"\nargs = []\n'
        updated = existing.rstrip() + "\n" + addition if existing.strip() else addition.lstrip()
        if not dry_run:
            cfg_path.parent.mkdir(parents=True, exist_ok=True)
            backup_file(cfg_path)
            cfg_path.write_text(updated, encoding="utf-8")
        action = "dry-run (would add MCP block)" if dry_run else "connected MCP in ~/.codex/config.toml"
    else:
        action = "already connected"
    return {"agent": "codex", "detected": True, "action": action, "files": [str(cfg_path)]}


def connect_json_mcp_client(name: str, cfg_path: Path, detect_paths: list[Path], cli_names: list[str], mcp_bin: str, dry_run: bool) -> dict[str, Any]:
    detected = bool(which_any(cli_names) or any(safe_exists(p) for p in detect_paths))
    if not detected:
        return {"agent": name, "detected": False, "action": "skipped (not installed)"}

    data = read_json_dict(cfg_path)
    servers = data.setdefault("mcpServers", {})
    if not isinstance(servers, dict):
        servers = {}
        data["mcpServers"] = servers
    servers["taskboard"] = {"command": mcp_bin, "args": []}

    if not dry_run:
        backup_file(cfg_path)
        write_json_atomic(cfg_path, data)
    return {
        "agent": name,
        "detected": True,
        "action": "dry-run" if dry_run else f"connected MCP in {cfg_path}",
        "files": [str(cfg_path)],
    }


def connect_opencode(mcp_bin: str, dry_run: bool) -> dict[str, Any]:
    cfg_path = HOME / ".config" / "opencode" / "opencode.json"
    detected = bool(which_any(["opencode"]) or safe_exists(cfg_path.parent))
    if not detected:
        return {"agent": "opencode", "detected": False, "action": "skipped (not installed)"}

    data = read_json_dict(cfg_path)
    mcp = data.setdefault("mcp", {})
    if not isinstance(mcp, dict):
        mcp = {}
        data["mcp"] = mcp
    mcp["taskboard"] = {
        "type": "local",
        "command": [mcp_bin],
        "enabled": True,
    }
    if not dry_run:
        backup_file(cfg_path)
        write_json_atomic(cfg_path, data)
    return {"agent": "opencode", "detected": True, "action": "dry-run" if dry_run else f"connected MCP in {cfg_path}", "files": [str(cfg_path)]}


def detect_ollama() -> dict[str, Any]:
    exe = which_any(["ollama"])
    if not exe:
        return {"agent": "ollama", "detected": False, "action": "skipped (not installed)"}
    models: list[str] = []
    try:
        out = subprocess.run([exe, "list"], capture_output=True, text=True, timeout=4)
        for line in out.stdout.splitlines()[1:]:
            parts = line.split()
            if parts:
                models.append(parts[0])
    except Exception:
        pass
    return {"agent": "ollama", "detected": True, "models": models, "action": "detected local models (enable in ~/.taskboard/config.json if desired)"}


def main() -> int:
    parser = argparse.ArgumentParser(description="Connect installed AI coding agents to TaskBoard via MCP and hooks.")
    parser.add_argument("--dry-run", action="store_true", help="Inspect installed agents without modifying config files")
    parser.add_argument("--only", nargs="*", default=None, help="Limit to specific agents: claude codex cursor windsurf antigravity gemini opencode ollama")
    args = parser.parse_args()

    mcp_bin = resolve_bin("taskboard-mcp")
    taskos_bin = resolve_bin("taskos")
    allow = {a.lower() for a in args.only} if args.only else None

    results: list[dict[str, Any]] = []
    if allow is None or "claude" in allow:
        results.append(connect_claude(mcp_bin, taskos_bin, args.dry_run))
    if allow is None or "codex" in allow:
        results.append(connect_codex(mcp_bin, args.dry_run))
    if allow is None or "cursor" in allow:
        results.append(connect_json_mcp_client(
            "cursor",
            HOME / ".cursor" / "mcp.json",
            [HOME / ".cursor", Path("/Applications/Cursor.app")],
            ["cursor"],
            mcp_bin,
            args.dry_run,
        ))
    if allow is None or "windsurf" in allow:
        results.append(connect_json_mcp_client(
            "windsurf",
            HOME / ".codeium" / "windsurf" / "mcp_config.json",
            [HOME / ".codeium" / "windsurf", Path("/Applications/Windsurf.app")],
            ["windsurf"],
            mcp_bin,
            args.dry_run,
        ))
    if allow is None or "antigravity" in allow or "agy" in allow:
        results.append(connect_json_mcp_client(
            "antigravity",
            HOME / ".gemini" / "config" / "mcp_config.json",
            [HOME / ".gemini" / "antigravity-cli", HOME / ".gemini" / "config"],
            ["agy"],
            mcp_bin,
            args.dry_run,
        ))
    if allow is None or "gemini" in allow:
        results.append(connect_json_mcp_client(
            "gemini",
            HOME / ".gemini" / "settings.json",
            [HOME / ".gemini"],
            ["gemini"],
            mcp_bin,
            args.dry_run,
        ))
    if allow is None or "opencode" in allow:
        results.append(connect_opencode(mcp_bin, args.dry_run))
    if allow is None or "ollama" in allow:
        results.append(detect_ollama())

    print(json.dumps({"ok": True, "dry_run": args.dry_run, "mcp_server": mcp_bin, "results": results}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
