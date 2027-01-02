#!/usr/bin/env bash
set -euo pipefail

SANDBOX_ROOT="${SANDBOX_ROOT:?SANDBOX_ROOT is required}"
SANDBOX_DEMO_APP="${SANDBOX_DEMO_APP:-0}"

PLASMA_PID=""
KDED_PID=""
DEMO_PID=""

cleanup() {
    set +e
    if [[ -n "$DEMO_PID" ]] && kill -0 "$DEMO_PID" 2>/dev/null; then
        kill "$DEMO_PID" 2>/dev/null || true
    fi
    if [[ -n "$PLASMA_PID" ]] && kill -0 "$PLASMA_PID" 2>/dev/null; then
        kill "$PLASMA_PID" 2>/dev/null || true
        wait "$PLASMA_PID" 2>/dev/null || true
    fi
    if [[ -n "$KDED_PID" ]] && kill -0 "$KDED_PID" 2>/dev/null; then
        kill "$KDED_PID" 2>/dev/null || true
        wait "$KDED_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT INT TERM

if command -v kded6 >/dev/null 2>&1; then
    kded6 >/dev/null 2>&1 &
    KDED_PID=$!
    sleep 0.6
fi

plasmashell --no-respawn &
PLASMA_PID=$!

QDBUS_BIN="$(command -v qdbus-qt6 || command -v qdbus6 || command -v qdbus || true)"
ready=0
for _ in $(seq 1 40); do
    if [[ -n "$QDBUS_BIN" ]] && "$QDBUS_BIN" org.kde.plasmashell /PlasmaShell org.freedesktop.DBus.Peer.Ping >/dev/null 2>&1; then
        ready=1
        break
    fi
    sleep 0.5
done

if [[ "$ready" -eq 1 && ! -f "$SANDBOX_ROOT/.layout_initialized" ]]; then
    LAYOUT_JS=$(cat <<'EOF'
for (const p of panels().slice()) {
    p.remove();
}

const topPanel = new Panel("org.kde.panel");
topPanel.location = "top";
topPanel.height = 34;
try { topPanel.floating = false; } catch (e) {}
try { topPanel.hiding = "none"; } catch (e) {}
try { topPanel.opacity = "translucent"; } catch (e) {}

topPanel.addWidget("com.macosglass.topbar");
const sp1 = topPanel.addWidget("org.kde.plasma.panelspacer");
sp1.currentConfigGroup = ["General"];
sp1.writeConfig("expanding", true);
topPanel.addWidget("com.macosglass.island");
const sp2 = topPanel.addWidget("org.kde.plasma.panelspacer");
sp2.currentConfigGroup = ["General"];
sp2.writeConfig("expanding", true);
const viW = topPanel.addWidget("com.macosglass.visualintelligence");
if (viW) {
    try { viW.globalShortcut = "Meta+Shift+Space"; } catch (e) {}
}
topPanel.addWidget("org.kde.plasma.systemtray");
topPanel.addWidget("com.macosglass.controlcenter");
topPanel.addWidget("com.macosglass.notifications");

const bottomPanel = new Panel("org.kde.panel");
bottomPanel.location = "bottom";
bottomPanel.height = 68;
try { bottomPanel.floating = true; } catch (e) {}
try { bottomPanel.hiding = "none"; } catch (e) {}
try { bottomPanel.lengthMode = "fit"; } catch (e) {}
try { bottomPanel.opacity = "translucent"; } catch (e) {}

const dockW = bottomPanel.addWidget("com.macosglass.dock");
if (dockW) {
    dockW.currentConfigGroup = ["General"];
    dockW.writeConfig("showLaunchpad", true);
    dockW.writeConfig("showLeadingSeparator", false);
    dockW.writeConfig("launcherMode", 0);
    dockW.writeConfig("launchpadCommand", "${QDBUS_BIN:-qdbus-qt6} org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.activateLauncherMenu");
    try { dockW.reloadConfig(); } catch (e) {}
}
try { bottomPanel.addWidget("org.kde.plasma.expandingiconstaskmanager"); } catch (e) {}
EOF
)
    if [[ -n "$QDBUS_BIN" ]] && "$QDBUS_BIN" org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "$LAYOUT_JS" >/dev/null 2>&1; then
        touch "$SANDBOX_ROOT/.layout_initialized"
    else
        echo "Warning: evaluateScript layout setup returned non-zero status" >&2
    fi
fi

if [[ "$SANDBOX_DEMO_APP" == "1" ]]; then
    if command -v konsole >/dev/null 2>&1; then
        konsole >/dev/null 2>&1 &
        DEMO_PID=$!
    elif command -v dolphin >/dev/null 2>&1; then
        dolphin >/dev/null 2>&1 &
        DEMO_PID=$!
    fi
fi

wait "$PLASMA_PID"

