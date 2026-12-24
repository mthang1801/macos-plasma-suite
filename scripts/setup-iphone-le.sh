#!/usr/bin/env bash
# Install the system service that keeps paired iPhones on Bluetooth LE, where their notifications work.
# See continuity/iphone_le_only.py for the reason. Needs sudo, unlike the rest of the suite.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE="$SCRIPT_DIR/../continuity/iphone_le_only.py"
UNIT="macos-iphone-le.service"
# Both can be set by the tests only: root must never run a file that a user can change.
HELPER_FILE="${SUITE_HELPER_FILE:-/usr/local/libexec/macos-plasma-suite/iphone-le-only}"
UNIT_FILE="${SUITE_UNIT_FILE:-/etc/systemd/system/$UNIT}"

ACTION="install"
DRY_RUN=0
for arg in "$@"; do
    case "$arg" in
        --install) ACTION="install" ;;
        --uninstall) ACTION="uninstall" ;;
        --status) ACTION="status" ;;
        --dry-run) DRY_RUN=1 ;;
        -h|--help)
            echo "Usage: $0 [--install | --uninstall | --status] [--dry-run]"
            echo "Keeps paired iPhones on Bluetooth LE, so that their notifications reach KDE after a restart."
            echo "The iPhone can then not use this computer for sound or calls; --uninstall gives that back."
            exit 0
            ;;
        *) echo "Unknown option: $arg" >&2; exit 1 ;;
    esac
done

unit_text() {
    cat <<EOF
[Unit]
Description=macOS Liquid Glass Plasma Suite — keep paired iPhones on Bluetooth LE for their notifications
After=bluetooth.service
PartOf=bluetooth.service

[Service]
Type=exec
RemainAfterExit=yes
ExecStart=$HELPER_FILE

[Install]
WantedBy=bluetooth.service
EOF
}

need_root() {
    if ! sudo -n true 2>/dev/null && [[ ! -t 0 ]]; then
        echo "This needs sudo. Run it in a terminal: ./scripts/setup-iphone-le.sh --$ACTION" >&2
        exit 1
    fi
}

case "$ACTION" in
    status)
        systemctl status "$UNIT" --no-pager || true
        ;;
    uninstall)
        if [[ ! -e "$UNIT_FILE" && ! -e "$HELPER_FILE" ]]; then
            echo "$UNIT is not installed."
            exit 0
        fi
        if [[ "$DRY_RUN" -eq 1 ]]; then
            echo "[DRY-RUN] Would remove $UNIT_FILE and $HELPER_FILE (sudo)"
            exit 0
        fi
        need_root
        sudo "$HELPER_FILE" --undo || true
        sudo systemctl disable --now "$UNIT" || true
        sudo rm -f "$UNIT_FILE" "$HELPER_FILE"
        sudo systemctl daemon-reload
        echo "Removed $UNIT. iPhones may use classic Bluetooth again."
        ;;
    install)
        if [[ "$DRY_RUN" -eq 1 ]]; then
            echo "[DRY-RUN] Would install $UNIT and $HELPER_FILE (sudo): keeps paired iPhones on Bluetooth LE"
            exit 0
        fi
        if cmp -s "$SOURCE" "$HELPER_FILE" && unit_text | cmp -s - "$UNIT_FILE" &&
            systemctl is-enabled --quiet "$UNIT"; then
            echo "$UNIT is up to date."
            exit 0
        fi
        need_root
        text="$(mktemp)"
        trap 'rm -f "$text"' EXIT
        unit_text > "$text"
        sudo install -D -o root -g root -m 755 "$SOURCE" "$HELPER_FILE"
        sudo install -D -o root -g root -m 644 "$text" "$UNIT_FILE"
        sudo systemctl daemon-reload
        sudo systemctl enable "$UNIT"
        sudo systemctl restart "$UNIT"
        echo "Installed $UNIT: paired iPhones stay on Bluetooth LE, so that their notifications arrive."
        echo "They can not use this computer for sound or calls. To give that back: ./scripts/setup-iphone-le.sh --uninstall"
        ;;
esac
