#!/usr/bin/env bash
# Stage plasmoids, shared helpers, and QML tests into an empty directory DEST.
# Run with any qmltestrunner (needs org.kde.plasma.plasma5support; offscreen):
#   tests/qml/stage.sh /tmp/qml-stage && \
#     QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software qmltestrunner -input /tmp/qml-stage
set -euo pipefail

if [[ $# -ne 1 || -z "$1" ]]; then
    echo "Usage: $0 DEST" >&2
    exit 1
fi

DEST="$1"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

if [[ -e "$DEST" || -L "$DEST" ]]; then
    if [[ ! -d "$DEST" ]]; then
        echo "Error: destination '$DEST' exists and is not a directory" >&2
        exit 1
    fi
    if [[ -n "$(ls -A "$DEST")" ]]; then
        echo "Error: destination '$DEST' exists and is not empty" >&2
        exit 1
    fi
else
    mkdir -p "$DEST"
fi

for widget in island controlcenter topbar visualintelligence notifications dock; do
    mkdir -p "$DEST/plasmoids/$widget"
    cp -a "$REPO_ROOT/plasmoids/$widget/contents" "$DEST/plasmoids/$widget/contents"
    mkdir -p "$DEST/plasmoids/$widget/contents/ui/shared"
    cp -a "$REPO_ROOT/shared/." "$DEST/plasmoids/$widget/contents/ui/shared/"
done

cp -a "$SCRIPT_DIR"/*.qml "$DEST/"

# A script for plasmashell, as a function of what it uses there.
{
    echo "function run(desktops, print, url) {"
    sed 's/@URL@/url/' "$REPO_ROOT/agent/src/theme/wallpaper.js"
    echo "}"
} > "$DEST/WallpaperScript.js"

# The tests toggle mute: the staged bridge must never reach the real audio server.
cp --remove-destination "$SCRIPT_DIR/stub_audio_bridge.py" \
    "$DEST/plasmoids/controlcenter/contents/code/audio_bridge.py"

# The helpers must never reach the real trash, folders, applications, menus, network or theme.
mkdir "$DEST/real"
for helper in dock/trash_helper dock/apps_scanner topbar/appmenu_bridge notifications/widgets_helper \
        controlcenter/theme_switcher controlcenter/suite_glass_sync; do
    widget="${helper%/*}" name="${helper#*/}"
    cp "$REPO_ROOT/plasmoids/$widget/contents/code/$name.py" "$DEST/real/"
    cp --remove-destination "$SCRIPT_DIR/stub_helper.py" "$DEST/plasmoids/$widget/contents/code/$name.py"
done

# tst_SystemServicesController counts, holds and answers the probe through a stub in a second copy
# of the widget (the other tests keep the real probe), and runs a fake agent on its private bus.
mkdir -p "$DEST/probe_stub"
cp -a "$DEST/plasmoids/controlcenter/contents" "$DEST/probe_stub/contents"
cp --remove-destination "$SCRIPT_DIR/stub_system_services_probe.py" \
    "$DEST/probe_stub/contents/code/system_services_probe.py"
cp "$SCRIPT_DIR/fake_agent.py" "$DEST/"
