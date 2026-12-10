#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_DIR"

echo "==> Building TaskBoard (macOS release)..."
swift build -c release --product TaskBoard
swift build -c release --product taskos

BIN_DIR="$(swift build -c release --show-bin-path)"
RESOURCES_BUNDLE="$BIN_DIR/TaskBoard_Shared.bundle"
APP_STAGE="$REPO_DIR/TaskBoard.app"
DEST_APP="${TASKBOARD_INSTALL_APP:-$HOME/Applications/TaskBoard.app}"
LOCAL_BIN="${TASKBOARD_LOCAL_BIN:-$HOME/.local/bin}"
BRAIN_HOME="${TASKBOARD_HOME:-$HOME/.taskboard}"
SUPPORT_DIR="${TASKBOARD_SUPPORT_DIR:-$HOME/Library/Application Support/TaskOS}"

if security find-identity -p codesigning 2>/dev/null | grep -q "TaskBoard Local Signing"; then
    SIGN_IDENTITY="TaskBoard Local Signing"
else
    SIGN_IDENTITY="-"
    echo "Note: 'TaskBoard Local Signing' cert not found; using ad-hoc signing (-)."
    echo "      Run scripts/setup.sh to create a stable local signing cert so Keychain tokens persist across rebuilds."
fi

echo "==> Bundling TaskBoard.app (signing identity: $SIGN_IDENTITY)..."
rm -rf "$APP_STAGE"
mkdir -p "$APP_STAGE/Contents/MacOS" "$APP_STAGE/Contents/Resources/brain"
install -m 755 "$BIN_DIR/TaskBoard" "$APP_STAGE/Contents/MacOS/TaskBoard"

if [[ -d "$RESOURCES_BUNDLE" ]]; then
    ditto "$RESOURCES_BUNDLE" "$APP_STAGE/Contents/Resources/TaskBoard_Shared.bundle"
fi

# Bundle brain scripts inside the app as a zero-config fallback
ditto "$REPO_DIR/brain" "$APP_STAGE/Contents/Resources/brain"

cp "$REPO_DIR/Resources/TaskBoard-Info.plist" "$APP_STAGE/Contents/Info.plist"
if [[ -f "$REPO_DIR/Resources/AppIcon.icns" ]]; then
    cp "$REPO_DIR/Resources/AppIcon.icns" "$APP_STAGE/Contents/Resources/AppIcon.icns"
fi
printf 'APPL????' > "$APP_STAGE/Contents/PkgInfo"
codesign --force --deep -s "$SIGN_IDENTITY" "$APP_STAGE"

# Gracefully quit running TaskBoard if open
if [[ "${TASKBOARD_SKIP_QUIT:-0}" != "1" ]] && osascript -e 'application id "dev.taskboard.app" is running' 2>/dev/null | grep -qi '^true$'; then
    echo "==> Quitting running TaskBoard..."
    osascript -e 'quit app id "dev.taskboard.app"' || true
    sleep 1
fi

mkdir -p "$(dirname "$DEST_APP")" "$LOCAL_BIN" "$BRAIN_HOME/bin"
rm -rf "$DEST_APP"
ditto "$APP_STAGE" "$DEST_APP"
codesign --force --deep -s "$SIGN_IDENTITY" "$DEST_APP"
if [[ "${TASKBOARD_SKIP_REGISTER:-0}" != "1" ]]; then
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST_APP" >/dev/null 2>&1 || true
fi

# Install taskos CLI and Brain shims into ~/.local/bin and ~/.taskboard/bin
install -m 755 "$BIN_DIR/taskos" "$LOCAL_BIN/taskos"
for bin_file in "$REPO_DIR"/brain/bin/*; do
    name="$(basename "$bin_file")"
    chmod +x "$bin_file"
    ln -sf "$bin_file" "$LOCAL_BIN/$name"
    ln -sf "$bin_file" "$BRAIN_HOME/bin/$name"
done

# Install local activity reconciler & auto-dispatch shims where TaskBoard expects them
mkdir -p "$SUPPORT_DIR"
cat > "$SUPPORT_DIR/taskos-reconcile.py" <<EOF
#!/usr/bin/env python3
import sys
sys.path.insert(0, "$REPO_DIR/brain/lib")
from taskboard_brain.reconcile import main
raise SystemExit(main())
EOF
chmod +x "$SUPPORT_DIR/taskos-reconcile.py"

cat > "$SUPPORT_DIR/taskos-autodispatch.py" <<EOF
#!/usr/bin/env python3
import argparse
import json
import sys
sys.path.insert(0, "$REPO_DIR/brain/lib")
from taskboard_brain import autopilot

parser = argparse.ArgumentParser()
parser.add_argument("--sync-fireflies", action="store_true")
parser.add_argument("--dispatch-now", action="store_true")
ns, _ = parser.parse_known_args()
sync = ns.sync_fireflies or not ns.dispatch_now
dispatch = ns.dispatch_now or not ns.sync_fireflies
res = autopilot.tick(sync_connectors=sync, dispatch=dispatch)
print(res.get("summary") or json.dumps(res, ensure_ascii=False))
raise SystemExit(0 if res.get("ok", True) else 1)
EOF
chmod +x "$SUPPORT_DIR/taskos-autodispatch.py"

echo ""
echo "Installed:"
echo "  App:   $DEST_APP"
echo "  CLI:   $LOCAL_BIN/taskos"
echo "  Brain: $LOCAL_BIN/taskboard-brain"
echo "  MCP:   $LOCAL_BIN/taskboard-mcp"
