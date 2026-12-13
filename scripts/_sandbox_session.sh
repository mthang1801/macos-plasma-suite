#!/usr/bin/env bash
set -euo pipefail

SANDBOX_ROOT="${SANDBOX_ROOT:?SANDBOX_ROOT is required}"
SANDBOX_DEMO_APP="${SANDBOX_DEMO_APP:-0}"

PLASMA_PID=""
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
}
trap cleanup EXIT INT TERM

plasmashell --no-respawn &
PLASMA_PID=$!

ready=0
for _ in $(seq 1 40); do
    if qdbus org.kde.plasmashell /PlasmaShell org.freedesktop.DBus.Peer.Ping >/dev/null 2>&1; then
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
topPanel.height = 30;
try { topPanel.floating = false; } catch (e) {}
try { topPanel.hiding = "none"; } catch (e) {}
try { topPanel.opacity = "translucent"; } catch (e) {}

topPanel.addWidget("com.macosglass.topbar");
topPanel.addWidget("org.kde.plasma.panelspacer");
topPanel.addWidget("org.kde.plasma.systemtray");
topPanel.addWidget("com.macosglass.controlcenter");
topPanel.addWidget("org.kde.plasma.digitalclock");

const bottomPanel = new Panel("org.kde.panel");
bottomPanel.location = "bottom";
bottomPanel.height = 76;
try { bottomPanel.floating = true; } catch (e) {}
try { bottomPanel.hiding = "none"; } catch (e) {}
try { bottomPanel.lengthMode = "fit"; } catch (e) {}
try { bottomPanel.opacity = "translucent"; } catch (e) {}
bottomPanel.addWidget("com.macosglass.dock");
EOF
)
    if qdbus org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "$LAYOUT_JS" >/dev/null 2>&1; then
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

