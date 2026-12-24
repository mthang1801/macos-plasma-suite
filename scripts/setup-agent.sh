#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

ACTION="install"
DRY_RUN=0

# Where the agent stores notifications; it ignores a relative XDG_DATA_HOME.
HISTORY_HOME="${XDG_DATA_HOME:-}"
[[ "$HISTORY_HOME" == /* ]] || HISTORY_HOME="$HOME/.local/share"
HISTORY_DIR="$HISTORY_HOME/macos-plasma-suite/history"

usage() {
    cat <<EOF
Usage: $0 [options]
Build and manage macosglass-agent, an optional user service. It tells the Control Center about
camera, microphone, screen capture, sleep blockers, location, Night Light and sound changes, counts
the trash and starts apps and folders for the Dock, reads the menus of applications for the Top Bar,
switches the theme, reads text and QR codes for Visual Intelligence, and keeps the notification
history that the Notification Center shows. As the widgets do without it, it gets the weather from
wttr.in and sends what you ask an AI, with the text or picture, to the AI you chose.

Notifications are kept for 7 days (default; a setting of the Notification Center changes it, 0 turns
the history off), at most 5,000, as they came and unencrypted, in:
  $HISTORY_DIR

Actions:
  --install             Build (needs cargo), install and start the service (default)
  --status              Show what is installed and the service state
  --uninstall           Stop and remove the service and its program; stored notifications stay

Options:
  --dry-run             Preview all steps without building or changing anything
  -h, --help            Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --install)
            ACTION="install"
            shift
            ;;
        --status)
            ACTION="status"
            shift
            ;;
        --uninstall)
            ACTION="uninstall"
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

DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}"
CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}"
CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}"
TARGET_DIR="$CACHE_DIR/macos-plasma-suite"
BIN_FILE="$DATA_DIR/macos-plasma-suite/bin/macosglass-agent"
UNIT_DIR="$CONFIG_DIR/systemd/user"
UNIT_NAME="macosglass-agent.service"
UNIT_FILE="$UNIT_DIR/$UNIT_NAME"

have_session() {
    [[ -n "${XDG_RUNTIME_DIR:-}" ]] && systemctl --user show-environment >/dev/null 2>&1
}

case "$ACTION" in
    status)
        if [[ -x "$BIN_FILE" ]]; then
            echo "Binary : $BIN_FILE"
        else
            echo "Binary : not installed ($BIN_FILE)"
        fi
        if [[ -f "$UNIT_FILE" ]]; then
            echo "Unit   : $UNIT_FILE"
        else
            echo "Unit   : not installed ($UNIT_FILE)"
        fi
        if have_session; then
            systemctl --user status "$UNIT_NAME" --no-pager || true
        else
            echo "Service: no user systemd session in this shell"
        fi
        exit 0
        ;;
    uninstall)
        if [[ "$DRY_RUN" -eq 1 ]]; then
            echo "[DRY-RUN] Would stop & disable $UNIT_NAME and delete:"
            echo "  $UNIT_FILE"
            echo "  $BIN_FILE"
            echo "[DRY-RUN] The notifications it stored would stay in:"
            echo "  $HISTORY_DIR"
            exit 0
        fi
        if have_session; then
            systemctl --user disable --now "$UNIT_NAME" >/dev/null 2>&1 || true
        else
            SYSTEMD_OFFLINE=1 systemctl --user disable "$UNIT_NAME" >/dev/null 2>&1 || true
        fi
        # Only what --install writes.
        rm -f -- "$UNIT_FILE" "$BIN_FILE" "$BIN_FILE.new"
        if have_session; then
            systemctl --user daemon-reload || true
        fi
        echo "Stopped and removed $UNIT_NAME and its program."
        echo "Stored notifications are not removed, and no longer expire. Delete this folder if you do"
        echo "not want to keep them:"
        echo "  $HISTORY_DIR"
        exit 0
        ;;
esac

# Default action: --install
if ! command -v cargo >/dev/null 2>&1; then
    echo "Skipped macosglass-agent: cargo (Rust) not found; System Services keeps using the Python probe, notifications get no history."
    exit 0
fi

if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "[DRY-RUN] Would build macosglass-agent with cargo in $TARGET_DIR"
    echo "[DRY-RUN] Would install $BIN_FILE and write $UNIT_FILE"
    echo "[DRY-RUN] Would run: systemctl --user daemon-reload, enable and restart $UNIT_NAME"
    exit 0
fi

echo "==> Building macosglass-agent"
# From inside the crate, so that rustup reads its rust-toolchain.toml.
(cd "$REPO_ROOT/agent" && CARGO_TARGET_DIR="$TARGET_DIR" cargo build --release --locked)

# Written next to the target and renamed: a running agent keeps its old file.
mkdir -p "$(dirname "$BIN_FILE")" "$UNIT_DIR"
install -m 755 "$TARGET_DIR/release/macosglass-agent" "$BIN_FILE.new"
mv -f "$BIN_FILE.new" "$BIN_FILE"

# The path as systemd reads it. ":" switches variable expansion off, so "$" stays as it is, and
# "%" is a specifier. Quotes and backslashes are refused in a program path, escaped or not, but not
# in an argument: there the shell is the program.
EXEC_PATH="${BIN_FILE//%/%%}"
if [[ "$BIN_FILE" == *[\\\"\']* ]]; then
    EXEC_PATH="${EXEC_PATH//\\/\\\\}"
    EXEC_PATH="${EXEC_PATH//\"/\\\"}"
    EXEC_LINE=":/bin/sh -c 'exec \"\$0\"' \"$EXEC_PATH\""
else
    EXEC_LINE=":\"$EXEC_PATH\""
fi

cat > "$UNIT_FILE" <<EOF
[Unit]
Description=macOS Liquid Glass Plasma Suite — System Services and notification history agent
PartOf=graphical-session.target
After=graphical-session.target
StartLimitBurst=5
StartLimitIntervalSec=180

[Service]
Type=notify
ExecStart=$EXEC_LINE
TimeoutStartSec=15
WatchdogSec=10
Restart=on-failure
RestartSec=2
MemoryMax=128M
NoNewPrivileges=yes

[Install]
WantedBy=graphical-session.target
EOF

if have_session; then
    systemctl --user daemon-reload
    systemctl --user enable "$UNIT_NAME"
    # Restart, not only start: an upgrade has to run the new binary. A unit that hit its start
    # limit is not restarted until it is reset; for one that did not, the reset may fail.
    systemctl --user reset-failed "$UNIT_NAME" >/dev/null 2>&1 || true
    systemctl --user restart "$UNIT_NAME"
    echo "Installed and started $UNIT_NAME."
else
    SYSTEMD_OFFLINE=1 systemctl --user enable "$UNIT_NAME" >/dev/null
    echo "Installed $UNIT_NAME; there is no user systemd session here, so it starts at the next login."
fi
