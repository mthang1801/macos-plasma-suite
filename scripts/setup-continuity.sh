#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

ACTION="install"
DRY_RUN=0
NO_QR=0
IPHONE_LE=1
LOCAL_PORT=18765
LAN_PORT=8765

usage() {
    cat <<EOF
Usage: $0 [options]
Install and manage the user-space KDE <-> Phone Continuity daemon (iPhone BLE ANCS + Android KDE Connect).

Actions:
  --install             Install Continuity daemon + systemd --user unit & print QR (default)
  --qr                  Print iPhone pairing QR code & setup URL
  --status              Show systemd user service status & current bridge state
  --start               Start/restart macos-continuity.service
  --stop                Stop macos-continuity.service
  --uninstall           Disable/remove macos-continuity.service and installed daemon files

Options:
  --local-port <N>      Loopback QML bridge port (default: 18765)
  --lan-port <N>        LAN / Tailscale Shortcuts API port (default: 8765)
  --no-iphone-le        Leave out macos-iphone-le.service (sudo), which keeps paired iPhones on Bluetooth LE.
                        iPhones can then use this computer for sound, but their notifications may stop
                        after a restart
  --no-qr               Skip printing the ASCII QR block after installation
  --dry-run             Preview all steps without modifying systemd or files
  -h, --help            Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --install)
            ACTION="install"
            shift
            ;;
        --qr)
            ACTION="qr"
            shift
            ;;
        --status)
            ACTION="status"
            shift
            ;;
        --start)
            ACTION="start"
            shift
            ;;
        --stop)
            ACTION="stop"
            shift
            ;;
        --uninstall)
            ACTION="uninstall"
            shift
            ;;
        --local-port)
            LOCAL_PORT="${2:?Missing value for --local-port}"
            shift 2
            ;;
        --lan-port)
            LAN_PORT="${2:?Missing value for --lan-port}"
            shift 2
            ;;
        --no-qr)
            NO_QR=1
            shift
            ;;
        --no-iphone-le)
            IPHONE_LE=0
            shift
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

for port_val in "$LOCAL_PORT" "$LAN_PORT"; do
    if ! [[ "$port_val" =~ ^[0-9]+$ ]] || [[ "$port_val" -lt 1024 || "$port_val" -gt 65535 ]]; then
        echo "Error: port must be an integer between 1024 and 65535 (got '$port_val')" >&2
        exit 1
    fi
done

DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}"
CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}"
INSTALL_DIR="$DATA_DIR/macos-plasma-suite/continuity"
UNIT_DIR="$CONFIG_DIR/systemd/user"
UNIT_FILE="$UNIT_DIR/macos-continuity.service"
CFG_FILE="$CONFIG_DIR/macos-plasma-suite/continuity.json"
PYTHON_BIN="$(command -v python3 || true)"

if [[ -z "$PYTHON_BIN" ]]; then
    echo "Error: python3 not found" >&2
    exit 1
fi

run_qr_print() {
    local target_daemon="$REPO_ROOT/continuity/daemon.py"
    if [[ ! -f "$target_daemon" && -f "$INSTALL_DIR/daemon.py" ]]; then
        target_daemon="$INSTALL_DIR/daemon.py"
    fi
    "$PYTHON_BIN" -B "$target_daemon" \
        --config "$CFG_FILE" \
        --local-port "$LOCAL_PORT" \
        --lan-port "$LAN_PORT" \
        --print-qr
}

case "$ACTION" in
    qr)
        run_qr_print
        exit 0
        ;;
    status)
        systemctl --user status macos-continuity.service --no-pager || true
        echo
        if "$PYTHON_BIN" - <<PY >/dev/null 2>&1
import urllib.request
urllib.request.urlopen("http://127.0.0.1:${LOCAL_PORT}/local/state", timeout=1.5).read()
PY
        then
            "$PYTHON_BIN" - <<PY
import json, urllib.request
data = json.loads(urllib.request.urlopen("http://127.0.0.1:${LOCAL_PORT}/local/state", timeout=2).read())
iph = data.get("iphone", {})
kdc = data.get("kdeconnect", {})
st = data.get("setup", {})
print("Bridge Online   :", True)
print("LAN Setup URL   :", st.get("setupUrl", ""))
print("iPhone (ANCS)   :", iph.get("connected"), "| Name:", iph.get("name") or "-", "| ANCS:", iph.get("ancsReady"), "| BLE Adv:", iph.get("bleAdvertising"), "| Battery:", iph.get("battery", -1))
print("Android (KDC)   :", kdc.get("connected"), "| Name:", kdc.get("name") or "-", "| Paired:", kdc.get("pairedCount", 0), "| Battery:", kdc.get("battery", -1))
print("Notifications   :", data.get("unreadCount", 0), "| Incoming Call:", data.get("hasIncomingCall", False))
PY
        else
            echo "Bridge Online   : False (http://127.0.0.1:${LOCAL_PORT}/local/state unreachable)"
        fi
        exit 0
        ;;
    start)
        if [[ "$DRY_RUN" -eq 1 ]]; then
            echo "[DRY-RUN] Would run: systemctl --user restart macos-continuity.service"
        else
            systemctl --user restart macos-continuity.service
            systemctl --user status macos-continuity.service --no-pager || true
        fi
        exit 0
        ;;
    stop)
        if [[ "$DRY_RUN" -eq 1 ]]; then
            echo "[DRY-RUN] Would run: systemctl --user stop macos-continuity.service"
        else
            systemctl --user stop macos-continuity.service || true
            echo "Stopped macos-continuity.service."
        fi
        exit 0
        ;;
    uninstall)
        if [[ "$DRY_RUN" -eq 1 ]]; then
            echo "[DRY-RUN] Would stop & disable macos-continuity.service and remove $UNIT_FILE and $INSTALL_DIR"
            "$SCRIPT_DIR/setup-iphone-le.sh" --uninstall --dry-run
            exit 0
        fi
        systemctl --user disable --now macos-continuity.service >/dev/null 2>&1 || true
        rm -f "$UNIT_FILE"
        systemctl --user daemon-reload >/dev/null 2>&1 || true
        rm -rf "$INSTALL_DIR"
        rm -f "${XDG_STATE_HOME:-$HOME/.local/state}/macos-plasma-suite/continuity-shown.json"
        "$SCRIPT_DIR/setup-iphone-le.sh" --uninstall || true
        echo "Uninstalled macos-continuity.service (kept config at $CFG_FILE; remove manually if desired)."
        exit 0
        ;;
esac

# Default action: --install
for mod in dbus_next aiohttp; do
    if ! "$PYTHON_BIN" -c "import $mod" >/dev/null 2>&1; then
        echo "Error: missing required Python module '$mod'" >&2
        exit 1
    fi
done

if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "[DRY-RUN] Would install continuity/ -> $INSTALL_DIR"
    echo "[DRY-RUN] Would write systemd --user unit: $UNIT_FILE"
    echo "[DRY-RUN] Would run: systemctl --user daemon-reload && systemctl --user enable --now macos-continuity.service"
    echo "[DRY-RUN] Local port: $LOCAL_PORT, LAN port: $LAN_PORT"
    if [[ "$IPHONE_LE" -eq 1 ]]; then
        "$SCRIPT_DIR/setup-iphone-le.sh" --install --dry-run
    fi
    exit 0
fi

echo "==> [1/4] Installing Continuity user-space daemon to $INSTALL_DIR"
rm -rf "$INSTALL_DIR"
mkdir -p "$INSTALL_DIR"
cp -a "$REPO_ROOT/continuity/." "$INSTALL_DIR/"
rm -rf "$INSTALL_DIR/tests" "$INSTALL_DIR/__pycache__"
chmod +x "$INSTALL_DIR/daemon.py"

echo "==> [2/4] Writing systemd --user service ($UNIT_FILE)"
mkdir -p "$UNIT_DIR"
cat > "$UNIT_FILE" <<EOF
[Unit]
Description=macOS Liquid Glass Plasma Suite — Phone Continuity Bridge (iPhone ANCS + Android KDE Connect)
After=plasma-plasmashell.service bluetooth.target

[Service]
Type=simple
ExecStart=$PYTHON_BIN -B $INSTALL_DIR/daemon.py --config $CFG_FILE --local-port $LOCAL_PORT --lan-port $LAN_PORT
Restart=on-failure
RestartSec=3

[Install]
WantedBy=default.target
EOF

echo "==> [3/4] Enabling and starting macos-continuity.service"
systemctl --user daemon-reload
systemctl --user enable --now macos-continuity.service
systemctl --user restart macos-continuity.service

if [[ "$IPHONE_LE" -eq 1 ]]; then
    "$SCRIPT_DIR/setup-iphone-le.sh" --install ||
        echo "Warning: without macos-iphone-le.service, iPhone notifications may stop after a restart." >&2
fi

ready=0
for _ in $(seq 1 20); do
    if "$PYTHON_BIN" - <<PY >/dev/null 2>&1
import urllib.request
urllib.request.urlopen("http://127.0.0.1:${LOCAL_PORT}/local/state", timeout=1.0).read()
PY
    then
        ready=1
        break
    fi
    sleep 0.3
done

if [[ "$ready" -eq 1 ]]; then
    if [[ "$NO_QR" -eq 1 ]]; then
        echo "==> [4/4] Continuity Bridge is ONLINE! Run './scripts/setup-continuity.sh --qr' or click 'QR Pair' in Dynamic Island -> Live tab to pair iPhone."
    else
        echo "==> [4/4] Continuity Bridge is ONLINE! Scan the QR below with iPhone Camera (same Wi-Fi):"
        echo
        run_qr_print
        echo
        echo "Quick Phone Setup:"
        echo "  - iPhone (0 extra apps): Pair Bluetooth -> tap (i) -> enable 'Share System Notifications', then scan QR above for 2-way Clipboard."
        echo "  - Android (100% auto)  : Pair in KDE Connect (or click 'Pair' inside Dynamic Island -> Live tab)."
    fi
else
    echo "Warning: service started but http://127.0.0.1:${LOCAL_PORT}/local/state did not respond yet." >&2
    echo "Check logs: journalctl --user -u macos-continuity.service -n 50 --no-pager" >&2
fi

