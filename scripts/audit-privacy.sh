#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"

python3 - "$REPO_DIR" <<'PY'
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])

SECRETS = re.compile(
    r"\bsk-(?:live|test|proj)-[A-Za-z0-9_-]{20,}\b|"
    r"\bntn_[A-Za-z0-9]{20,}\b|"
    r"\bxox[bpex]-[A-Za-z0-9-]{20,}\b|"
    r"\bgh[posu]_[A-Za-z0-9]{20,}\b|"
    r"\bAIza[A-Za-z0-9_-]{25,}\b|"
    r"-----BEGIN [A-Z ]*PRIVATE KEY-----"
)

# Catch accidental hardcoded real Slack IDs (allow synthetic EXAMPLE / 0123456789 / 0987654321 / OTHER placeholders)
SLACK_ID = re.compile(r"\b[TUCWDA]0[A-Z0-9]{8,10}\b")
SYNTHETIC_ID = re.compile(r"(?:EXAMPLE|0123456789|0987654321|OTHER)")

# Catch accidental Tailscale CGNAT IPs (100.64.0.0/10)
TAILSCALE_IP = re.compile(r"\b100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d{1,3}\.\d{1,3}\b")

issues = []
for p in sorted(root.rglob("*")):
    if not p.is_file():
        continue
    if any(part.startswith(".build") for part in p.parts) or ".git" in p.parts or p.name == "audit-privacy.sh":
        continue
    if p.suffix not in {".swift", ".py", ".sh", ".md", ".txt", ".json", ".plist", ".toml"}:
        continue
    text = p.read_text(encoding="utf-8", errors="ignore")
    for m in SECRETS.finditer(text):
        line_no = text.count("\n", 0, m.start()) + 1
        issues.append(f"SECRET   {p.relative_to(root)}:{line_no} -> {m.group(0)[:24]!r}")
    for m in SLACK_ID.finditer(text):
        if SYNTHETIC_ID.search(m.group(0)):
            continue
        line_no = text.count("\n", 0, m.start()) + 1
        issues.append(f"SLACK_ID {p.relative_to(root)}:{line_no} -> {m.group(0)!r}")
    for m in TAILSCALE_IP.finditer(text):
        line_no = text.count("\n", 0, m.start()) + 1
        issues.append(f"NET_IP   {p.relative_to(root)}:{line_no} -> {m.group(0)!r}")

if issues:
    print(f"FAIL: Found {len(issues)} secret/PII hygiene issue(s):")
    for row in issues[:80]:
        print(" ", row)
    sys.exit(1)

print("PASS: Public secret & PII hygiene audit clean (0 issues across repo).")
PY
