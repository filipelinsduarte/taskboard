"""Agent-agnostic local AI CLI chat runner (Claude Code, Codex, Gemini CLI, agy, OpenCode, Ollama, custom)."""

from __future__ import annotations

import os
import subprocess
import sys
from typing import Any

from . import config


def _pick_provider(requested_model: str, cfg: dict[str, Any]) -> tuple[str, str | None, dict[str, Any]]:
    providers = config.detect_installed_providers(cfg)
    low = (requested_model or "").strip().lower()

    preferred_order: list[str]
    if "claude" in low or "opus" in low or "sonnet" in low or "haiku" in low:
        preferred_order = ["claude", "codex", "gemini", "agy", "opencode", "ollama", "custom"]
    elif "gpt" in low or "codex" in low or "o3" in low or "o4" in low:
        preferred_order = ["codex", "claude", "gemini", "agy", "opencode", "ollama", "custom"]
    elif "gemini" in low or "neon" in low:
        preferred_order = ["agy", "gemini", "claude", "codex", "opencode", "ollama", "custom"]
    elif "ollama" in low or "local" in low:
        preferred_order = ["ollama", "claude", "codex", "gemini", "agy", "opencode", "custom"]
    else:
        default_prov = str(cfg.get("default_provider") or "auto").lower()
        base = ["claude", "codex", "gemini", "agy", "opencode", "ollama", "custom"]
        preferred_order = ([default_prov] + [p for p in base if p != default_prov]) if default_prov in base else base

    for name in preferred_order:
        info = providers.get(name, {})
        if info.get("installed") and info.get("enabled"):
            return name, info.get("path"), cfg.get("providers", {}).get(name, {})
    for name in preferred_order:
        info = providers.get(name, {})
        if info.get("installed"):
            return name, info.get("path"), cfg.get("providers", {}).get(name, {})
    return "none", None, {}


def run_prompt(
    prompt: str,
    *,
    tier: str = "fast",
    timeout: int = 90,
    model_arg: str = "",
    effort_arg: str = "",
) -> tuple[int, str, str]:
    cfg = config.load_config()
    provider, exe, spec = _pick_provider(model_arg, cfg)
    if not exe:
        return (
            1,
            "",
            "No supported AI CLI found on PATH. Install Claude Code (`claude`), Codex (`codex`), Gemini CLI (`gemini`), OpenCode (`opencode`), or Ollama (`ollama`), or configure `providers.custom` in ~/.taskboard/config.json.",
        )

    cmd: list[str]
    stdin_text: str | None = None

    if provider == "claude":
        cmd = [exe, "-p", "--output-format", "text"]
        if model_arg and "claude" in model_arg.lower():
            cmd.extend(["--model", model_arg])
        stdin_text = prompt
    elif provider == "codex":
        cmd = [exe, "exec", "--skip-git-repo-check"]
        if model_arg and ("gpt" in model_arg.lower() or "o3" in model_arg.lower() or "o4" in model_arg.lower() or "codex" in model_arg.lower()):
            cmd.extend(["-m", model_arg])
        cmd.append("-")
        stdin_text = prompt
    elif provider == "agy":
        cmd = [exe, "-p", prompt, "--sandbox", "--disable-slash-commands", "--print-timeout", f"{max(15, timeout)}s"]
        if model_arg and ("gemini" in model_arg.lower() or "neon" in model_arg.lower()):
            cmd.extend(["--model", model_arg])
    elif provider == "gemini":
        cmd = [exe, "-p", prompt]
        if model_arg and "gemini" in model_arg.lower():
            cmd.extend(["-m", model_arg])
    elif provider == "opencode":
        cmd = [exe, "run", prompt]
    elif provider == "ollama":
        ollama_model = str(spec.get("model") or "llama3.2")
        cmd = [exe, "run", ollama_model]
        stdin_text = prompt
    else:
        extra = spec.get("args") if isinstance(spec.get("args"), list) else []
        cmd = [exe] + [str(x) for x in extra]
        stdin_text = prompt

    env = dict(os.environ)
    env["TASKBOARD_INTERNAL_CALL"] = "1"
    try:
        proc = subprocess.run(
            cmd,
            input=stdin_text,
            capture_output=True,
            text=True,
            timeout=max(10, int(timeout)),
            env=env,
        )
        return proc.returncode, proc.stdout.strip(), proc.stderr.strip()
    except subprocess.TimeoutExpired:
        return 124, "", f"{provider} timed out after {timeout}s"
    except Exception as exc:
        return 1, "", str(exc)


def main(argv: list[str] | None = None) -> int:
    args = argv if argv is not None else sys.argv[1:]
    tier = args[0] if len(args) > 0 else "fast"
    timeout = int(args[1]) if len(args) > 1 and args[1].isdigit() else 90
    model_arg = args[2] if len(args) > 2 else ""
    effort_arg = args[3] if len(args) > 3 else ""
    prompt = sys.stdin.read()
    code, out, err = run_prompt(prompt, tier=tier, timeout=timeout, model_arg=model_arg, effort_arg=effort_arg)
    if out:
        sys.stdout.write(out + "\n")
    if err and code != 0:
        sys.stderr.write(err + "\n")
    return code


if __name__ == "__main__":
    raise SystemExit(main())

