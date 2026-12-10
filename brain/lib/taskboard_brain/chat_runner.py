"""Agent-agnostic local AI CLI runner (Claude Code, Codex, Antigravity, Gemini CLI, OpenCode, Cursor, Ollama, custom)."""

from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path
from typing import Any

from . import config

MODEL_ERROR_HINTS = (
    "model not found",
    "unknown model",
    "invalid model",
    "not supported",
    "does not exist",
    "unavailable model",
    "unsupported model",
    "no access to model",
)


def _pick_provider(
    requested_model: str,
    cfg: dict[str, Any],
    provider_override: str = "",
) -> tuple[str, str | None, dict[str, Any]]:
    providers = config.detect_installed_providers(cfg)
    low = (requested_model or "").strip().lower()
    override = (provider_override or "").strip().lower()
    base = list(config.PROVIDER_ORDER)

    preferred_order: list[str]
    if override and override not in ("auto", "local", "default") and override in base:
        preferred_order = [override] + [p for p in base if p != override]
    elif "claude" in low or "opus" in low or "sonnet" in low or "haiku" in low:
        preferred_order = ["claude", "codex", "agy", "gemini", "opencode", "cursor", "ollama", "custom"]
    elif "gpt" in low or "codex" in low or "o3" in low or "o4" in low:
        preferred_order = ["codex", "claude", "agy", "gemini", "opencode", "cursor", "ollama", "custom"]
    elif "gemini" in low or "neon" in low:
        preferred_order = ["agy", "gemini", "claude", "codex", "opencode", "cursor", "ollama", "custom"]
    elif "ollama" in low or "local" in low:
        preferred_order = ["ollama", "claude", "codex", "agy", "gemini", "opencode", "cursor", "custom"]
    else:
        default_prov = str(cfg.get("default_provider") or "auto").lower()
        preferred_order = ([default_prov] + [p for p in base if p != default_prov]) if default_prov in base else base

    # Prefer enabled + installed first
    for name in preferred_order:
        info = providers.get(name, {})
        if info.get("installed") and info.get("enabled"):
            return name, info.get("path"), cfg.get("providers", {}).get(name, {})
    # Fallback to any installed provider (except disabled ollama/custom unless explicitly asked)
    for name in preferred_order:
        info = providers.get(name, {})
        if info.get("installed") and (name not in ("ollama", "custom") or name == override):
            return name, info.get("path"), cfg.get("providers", {}).get(name, {})
    return "none", None, {}


def _is_auto_model(model_arg: str) -> bool:
    low = (model_arg or "").strip().lower()
    return low in ("", "auto", "default", "local")


def _build_command(
    provider: str,
    exe: str,
    spec: dict[str, Any],
    prompt: str,
    *,
    timeout: int,
    model_arg: str,
    autonomous: bool,
    cwd: str | None,
) -> tuple[list[str], str | None]:
    use_model = "" if _is_auto_model(model_arg) else model_arg.strip()
    stdin_text: str | None = None

    if provider == "claude":
        cmd = [exe, "-p", "--output-format", "text"]
        if use_model and "claude" in use_model.lower():
            cmd.extend(["--model", use_model])
        if autonomous:
            allowed = spec.get("worker_allowed_tools")
            if isinstance(allowed, list) and allowed:
                cmd.extend(["--allowedTools", ",".join(str(t) for t in allowed if str(t).strip())])
        extra = spec.get("worker_args" if autonomous else "chat_args")
        if isinstance(extra, list):
            cmd.extend([str(x) for x in extra])
        stdin_text = prompt
    elif provider == "codex":
        cmd = [exe, "exec", "--skip-git-repo-check"]
        if cwd:
            cmd.extend(["-C", cwd])
        if use_model and any(tok in use_model.lower() for tok in ("gpt", "o3", "o4", "codex")):
            cmd.extend(["-m", use_model])
        extra = spec.get("worker_args" if autonomous else "chat_args")
        if isinstance(extra, list):
            cmd.extend([str(x) for x in extra])
        cmd.append("-")
        stdin_text = prompt
    elif provider == "agy":
        cmd = [exe, "-p", prompt, "--sandbox", "--disable-slash-commands", "--print-timeout", f"{max(15, timeout)}s"]
        if use_model and ("gemini" in use_model.lower() or "neon" in use_model.lower()):
            cmd.extend(["--model", use_model])
    elif provider == "gemini":
        cmd = [exe, "-p", prompt]
        if use_model and "gemini" in use_model.lower():
            cmd.extend(["-m", use_model])
    elif provider == "opencode":
        cmd = [exe, "run", prompt]
    elif provider == "cursor":
        cmd = [exe, "-p", prompt]
    elif provider == "ollama":
        ollama_model = str(spec.get("model") or "llama3.2")
        cmd = [exe, "run", ollama_model]
        stdin_text = prompt
    else:
        raw_args = spec.get("args") if isinstance(spec.get("args"), list) else []
        prompt_via = str(spec.get("prompt_via") or "stdin").lower()
        rendered_args = [str(x).replace("{prompt}", prompt) for x in raw_args]
        cmd = [exe] + rendered_args
        if prompt_via == "arg" and not any("{prompt}" in str(x) for x in raw_args):
            cmd.append(prompt)
            stdin_text = None
        elif any("{prompt}" in str(x) for x in raw_args):
            stdin_text = None
        else:
            stdin_text = prompt

    return cmd, stdin_text


def _exec_once(
    cmd: list[str],
    stdin_text: str | None,
    *,
    timeout: int,
    cwd: str | None,
    provider: str,
) -> tuple[int, str, str]:
    env = dict(os.environ)
    env["TASKBOARD_INTERNAL_CALL"] = "1"
    extra_bins = [
        str(Path.home() / ".local" / "bin"),
        str(Path.home() / ".taskboard" / "bin"),
        "/opt/homebrew/bin",
        "/usr/local/bin",
        str(Path.home() / ".npm-global" / "bin"),
        str(Path.home() / ".opencode" / "bin"),
    ]
    env["PATH"] = os.pathsep.join(extra_bins + [env.get("PATH", "")])
    try:
        proc = subprocess.run(
            cmd,
            input=stdin_text,
            capture_output=True,
            text=True,
            timeout=max(10, int(timeout)),
            cwd=cwd,
            env=env,
        )
        return proc.returncode, proc.stdout.strip(), proc.stderr.strip()
    except subprocess.TimeoutExpired:
        return 124, "", f"{provider} timed out after {timeout}s"
    except Exception as exc:
        return 1, "", str(exc)


def run_prompt(
    prompt: str,
    *,
    tier: str = "fast",
    timeout: int = 90,
    model_arg: str = "",
    effort_arg: str = "",
    autonomous: bool = False,
    cwd: str | None = None,
    provider_override: str = "",
) -> tuple[int, str, str]:
    cfg = config.load_config()
    provider, exe, spec = _pick_provider(model_arg, cfg, provider_override=provider_override)
    if not exe:
        return (
            1,
            "",
            "No supported AI CLI found on PATH. Install Claude Code (`claude`), Codex (`codex`), Antigravity (`agy`), Gemini CLI (`gemini`), OpenCode (`opencode`), Cursor CLI (`agent`), or Ollama (`ollama`), or configure `providers.custom` in ~/.taskboard/config.json.",
        )

    cmd, stdin_text = _build_command(
        provider,
        exe,
        spec,
        prompt,
        timeout=timeout,
        model_arg=model_arg,
        autonomous=autonomous,
        cwd=cwd,
    )
    code, out, err = _exec_once(cmd, stdin_text, timeout=timeout, cwd=cwd, provider=provider)

    # Graceful fallback: if a specific model slug isn't available in the user's CLI tier, retry with CLI default model
    if code != 0 and not _is_auto_model(model_arg):
        combined = f"{out}\n{err}".lower()
        if any(h in combined for h in MODEL_ERROR_HINTS):
            fallback_cmd, fallback_stdin = _build_command(
                provider,
                exe,
                spec,
                prompt,
                timeout=timeout,
                model_arg="",
                autonomous=autonomous,
                cwd=cwd,
            )
            code, out, err = _exec_once(fallback_cmd, fallback_stdin, timeout=timeout, cwd=cwd, provider=provider)

    return code, out, err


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
