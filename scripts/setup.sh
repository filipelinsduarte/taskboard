#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
USER_NAME=""
SKIP_CONNECT_AGENTS=0
SKIP_LAUNCH=0
SKIP_AUTOPILOT=0
CREATE_CERT=1

while [[ $# -gt 0 ]]; do
    case "$1" in
        --user-name) USER_NAME="$2"; shift 2 ;;
        --skip-connect-agents) SKIP_CONNECT_AGENTS=1; shift ;;
        --skip-launch) SKIP_LAUNCH=1; shift ;;
        --no-autopilot) SKIP_AUTOPILOT=1; shift ;;
        --no-cert) CREATE_CERT=0; shift ;;
        -h|--help)
            echo "Usage: scripts/setup.sh [--user-name \"Your Name\"] [--skip-connect-agents] [--skip-launch] [--no-autopilot] [--no-cert]"
            exit 0
            ;;
        *) echo "Unknown flag: $1" >&2; exit 2 ;;
    esac
done

echo "==> TaskBoard macOS Setup"

# 1. Prerequisites
if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Error: TaskBoard requires macOS 15.0 or newer." >&2
    exit 1
fi
for tool in swift python3 openssl security codesign; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "Error: Missing required tool '$tool'. Install Xcode Command Line Tools: xcode-select --install" >&2
        exit 1
    fi
done

# 2. Optional stable self-signed local code-signing certificate so Keychain tokens survive rebuilds
if [[ "$CREATE_CERT" -eq 1 ]]; then
    if ! security find-identity -p codesigning 2>/dev/null | grep -q "TaskBoard Local Signing"; then
        echo "==> Creating local code-signing identity 'TaskBoard Local Signing' (keeps Keychain tokens valid across rebuilds)..."
        TMP_CERT="$(mktemp -d)"
        cat > "$TMP_CERT/cert.cfg" <<'EOF'
[ req ]
distinguished_name = dn
x509_extensions = v3_ext
prompt = no
[ dn ]
CN = TaskBoard Local Signing
[ v3_ext ]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = codeSigning
EOF
        if openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
            -keyout "$TMP_CERT/key.pem" -out "$TMP_CERT/cert.pem" \
            -config "$TMP_CERT/cert.cfg" >/dev/null 2>&1 \
           && openssl pkcs12 -export -inkey "$TMP_CERT/key.pem" -in "$TMP_CERT/cert.pem" \
            -passout pass:taskboard-local -out "$TMP_CERT/cert.p12" >/dev/null 2>&1; then
            security import "$TMP_CERT/cert.p12" -k "$HOME/Library/Keychains/login.keychain-db" \
                -P taskboard-local -T /usr/bin/codesign >/dev/null 2>&1 || true
            security add-trusted-cert -p codeSign -k "$HOME/Library/Keychains/login.keychain-db" \
                "$TMP_CERT/cert.pem" >/dev/null 2>&1 || true
        fi
        rm -rf "$TMP_CERT"
    fi
fi

# 3. Build & install TaskBoard.app + taskos + brain shims
chmod +x "$REPO_DIR/scripts/build.sh" "$REPO_DIR/scripts/connect-agents.py"
"$REPO_DIR/scripts/build.sh"

# 4. Initialize ~/.taskboard Brain home
echo "==> Initializing local TaskBoard Brain (~/.taskboard)..."
INIT_ARGS=()
if [[ -n "$USER_NAME" ]]; then
    INIT_ARGS+=(--user-name "$USER_NAME")
fi
"$HOME/.local/bin/taskboard-brain" init "${INIT_ARGS[@]}"

# 5. Auto-connect installed AI coding agents via MCP & session hooks
if [[ "$SKIP_CONNECT_AGENTS" -eq 0 ]]; then
    echo "==> Connecting installed AI coding agents to TaskBoard MCP..."
    python3 "$REPO_DIR/scripts/connect-agents.py"
fi

# 6. Install local background Autopilot LaunchAgent (picks up open tasks, decisions & connectors every 3m)
if [[ "$SKIP_AUTOPILOT" -eq 0 ]]; then
    echo "==> Installing local Autopilot background service (dev.taskboard.autopilot)..."
    "$HOME/.local/bin/taskboard-brain" service install || true
fi

# 7. Run self-tests on installed binary
echo "==> Running built-in TaskBoard self-tests..."
"$HOME/Applications/TaskBoard.app/Contents/MacOS/TaskBoard" --selftest-draft-meta

# 8. Launch TaskBoard
if [[ "$SKIP_LAUNCH" -eq 0 ]]; then
    echo "==> Launching TaskBoard..."
    open "$HOME/Applications/TaskBoard.app"
fi

echo ""
echo "Done! Next steps:"
echo "  1. Ensure ~/.local/bin is in your PATH (export PATH=\"\$HOME/.local/bin:\$PATH\")."
echo "  2. Open TaskBoard -> Settings -> Connections (Cmd+,) to link Gmail, Outlook, Slack, Notion, or Fireflies."
echo "  3. Add any other tool (Microsoft Teams, Granola, Fathom, Otter, Discord, Linear, Jira) via ~/.taskboard/config/connectors.json or ~/.taskboard/inbox/transcripts/."
echo "  4. Check background Autopilot anytime with: taskboard-brain service status (or pause/resume via taskboard-brain autopilot pause|resume)."
echo "  5. Restart any open AI coding agents (Claude Code, Codex, Antigravity, Cursor, etc.) so they pick up the 'taskboard' MCP server."
