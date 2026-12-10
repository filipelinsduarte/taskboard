"""macOS LaunchAgent installer and status inspector for TaskBoard Autopilot."""

from __future__ import annotations

import os
import plistlib
import subprocess
import sys
from pathlib import Path
from typing import Any

from . import autopilot, config, paths

LABEL = "dev.taskboard.autopilot"


def plist_path() -> Path:
    return Path.home() / "Library" / "LaunchAgents" / f"{LABEL}.plist"


def _resolve_brain_bin() -> str:
    for cand in (
        Path.home() / ".local" / "bin" / "taskboard-brain",
        paths.brain_home() / "bin" / "taskboard-brain",
        Path(__file__).resolve().parent.parent.parent / "bin" / "taskboard-brain",
    ):
        if cand.exists() and os.access(cand, os.X_OK):
            return str(cand)
    return str(Path.home() / ".local" / "bin" / "taskboard-brain")


def build_plist(interval_seconds: int = 180) -> dict[str, Any]:
    home = str(Path.home())
    brain_bin = _resolve_brain_bin()
    lib_dir = str(Path(__file__).resolve().parent.parent)
    log_dir = paths.logs_dir()
    log_dir.mkdir(parents=True, exist_ok=True)
    path_env = os.pathsep.join([
        f"{home}/.local/bin",
        f"{paths.brain_home()}/bin",
        "/opt/homebrew/bin",
        "/usr/local/bin",
        f"{home}/.npm-global/bin",
        f"{home}/.opencode/bin",
        f"{home}/.cargo/bin",
        f"{home}/.cursor/bin",
        "/usr/bin",
        "/bin",
        "/usr/sbin",
        "/sbin",
    ])
    return {
        "Label": LABEL,
        "ProgramArguments": [brain_bin, "autopilot", "tick"],
        "StartInterval": max(60, int(interval_seconds)),
        "RunAtLoad": True,
        "ThrottleInterval": 30,
        "ProcessType": "Background",
        "LowPriorityIO": True,
        "Nice": 10,
        "StandardOutPath": str(log_dir / "autopilot.out.log"),
        "StandardErrorPath": str(log_dir / "autopilot.err.log"),
        "EnvironmentVariables": {
            "HOME": home,
            "PATH": path_env,
            "TASKBOARD_HOME": str(paths.brain_home()),
            "PYTHONPATH": lib_dir,
        },
    }


def install(interval_seconds: int | None = None, load: bool = True) -> dict[str, Any]:
    if sys.platform != "darwin":
        return {"ok": False, "error": "LaunchAgent service installation is only supported on macOS."}
    cfg = config.load_config()
    interval = int(interval_seconds or cfg.get("autopilot", {}).get("interval_seconds", 180))
    target = plist_path()
    target.parent.mkdir(parents=True, exist_ok=True)
    plist_data = build_plist(interval_seconds=interval)
    with target.open("wb") as fh:
        plistlib.dump(plist_data, fh)

    loaded = False
    load_err = ""
    if load:
        uid = os.getuid()
        subprocess.run(["/bin/launchctl", "bootout", f"gui/{uid}", str(target)], capture_output=True, check=False)
        proc = subprocess.run(["/bin/launchctl", "bootstrap", f"gui/{uid}", str(target)], capture_output=True, text=True, check=False)
        if proc.returncode == 0:
            loaded = True
        else:
            # Fallback for older launchctl contexts
            proc2 = subprocess.run(["/bin/launchctl", "load", "-w", str(target)], capture_output=True, text=True, check=False)
            loaded = proc2.returncode == 0
            load_err = (proc2.stderr or proc.stderr or "").strip()

    return {
        "ok": True,
        "label": LABEL,
        "plist": str(target),
        "interval_seconds": interval,
        "loaded": loaded,
        "load_note": load_err or None,
    }


def uninstall() -> dict[str, Any]:
    target = plist_path()
    if sys.platform == "darwin" and target.exists():
        uid = os.getuid()
        subprocess.run(["/bin/launchctl", "bootout", f"gui/{uid}", str(target)], capture_output=True, check=False)
        subprocess.run(["/bin/launchctl", "unload", "-w", str(target)], capture_output=True, check=False)
        try:
            target.unlink()
        except OSError:
            pass
    return {"ok": True, "label": LABEL, "removed": not target.exists()}


def status() -> dict[str, Any]:
    target = plist_path()
    installed = target.exists()
    loaded = False
    if sys.platform == "darwin":
        proc = subprocess.run(["/bin/launchctl", "list"], capture_output=True, text=True, check=False)
        loaded = LABEL in (proc.stdout or "")
    return {
        "ok": True,
        "label": LABEL,
        "plist": str(target),
        "installed": installed,
        "loaded": loaded,
        "autopilot": autopilot.status(),
    }
