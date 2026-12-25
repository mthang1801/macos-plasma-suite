#!/usr/bin/env bash
# record.sh WORK SCENE [dark|light]
# Runs one scene of scenes.py on the real tab, in a private headless KWin and
# Plasma with its own home, no network and a scripted stand-in for the service.
# The result is in WORK/out-SCENE-THEME (frames/ and shots/).
set -euo pipefail
die() { echo "$*" >&2; exit 2; }
[[ $# -ge 2 && -n $1 ]] || die "usage: $0 WORK main|composer|history|models|pictures|large [dark|light]"
demo=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$demo/../../.." && pwd)
work=$(realpath -m "$1")
scene=$2
theme=${3:-dark}
# SCENE and THEME become parts of paths that are removed below: known values only.
case $scene in main|composer|history|models|pictures|large) ;; *) die "no such scene: '$scene'" ;; esac
case $theme in dark|light) ;; *) die "no such theme: '$theme' (dark or light)" ;; esac
# The session puts its own folders over /home, /tmp and /run, and hides no home
# outside /home.
case $work/ in //|/home/*|/tmp/*|/run/*) die "WORK must be outside /, /home, /tmp and /run" ;; esac
case $(realpath -m "$HOME")/ in /home/?*) ;; *) die "HOME is not below /home: the session would see it" ;; esac
tree=$work/tree-$scene-$theme
out=$work/out-$scene-$theme
rm -rf -- "$tree" "$out"
mkdir -p "$tree/island-ai/tests/agyvm"
cp -a "$repo/plasmoids" "$repo/shared" "$repo/scripts" "$tree/"
mkdir -p "$tree/tests"
cp -a "$repo/tests/bench" "$tree/tests/"
cp -a "$repo/island-ai/tests/agyvm/kde" "$tree/island-ai/tests/agyvm/"
cp -a "$demo" "$tree/island-ai/tests/demo"
demo_in=$tree/island-ai/tests/demo

# The tab, patched into the copy of the Island as the trial VM does it.
ui=$tree/plasmoids/island/contents/ui
tab=$tree/island-ai/tests/agyvm/kde/interactive
cp "$tab/TrialChat.qml" "$tab/AgentPanel.qml" "$tab"/Ai*.js "$tab"/Ai*.qml "$ui/"
bash "$tree/island-ai/tests/agyvm/kde/overlay-ui.sh" "$ui"
# The probe tells the pointer where things are; it draws nothing.
python3 - "$ui/TrialChat.qml" "$demo/Probe.qml" <<'PY'
import sys
path, probe = sys.argv[1], open(sys.argv[2]).read()
source = open(path).read()
end = source.rindex("}")
open(path, "w").write(source[:end] + probe + "}\n")
PY

screen_w=${SCREEN_W:-1920} screen_h=${SCREEN_H:-1200} scale=${SCALE:-1.25}
session=$tree/tests/bench/session.sh
# The suite's theme, a home of its own name, and the size of the screen.
python3 - "$session" "$demo_in/theme.py" "$repo" "$theme" "$screen_w" "$screen_h" "$scale" <<'PY'
import sys
path, themer, repo, theme, w, h, scale = sys.argv[1:]
source = open(path).read()
def patch(old, new):
    global source
    if source.count(old) != 1:
        sys.exit("session.sh changed: cannot patch " + old)
    source = source.replace(old, new)
patch('chmod 700 "$DIR/run" || exit 2\n',
      'chmod 700 "$DIR/run" || exit 2\npython3 "%s" "$DIR/home" "%s" %s || exit 2\n' % (themer, repo, theme))
patch('--bind "$DIR/home" "$HOME" \\\n',
      '--tmpfs /home \\\n        --bind "$DIR/home" /home/demo \\\n        --setenv HOME /home/demo \\\n')
patch('--width 1920 --height 1080', '--width %s --height %s' % (w, h))
patch('apply_and_verify_layout "\\$OUT0" "0,0" "1" "1"', 'apply_and_verify_layout "\\$OUT0" "0,0" "%s" "1"' % scale)
open(path, "w").write(source)
PY

cat > "$work/run-$scene-$theme.sh" <<EOF
export BENCH_DIR
python3 "$demo_in/scenes.py" "$scene" "$theme"
EOF
driver=()
if [[ $scene != main ]]; then
    printf '    Timer { interval: 7000; running: true; onTriggered: root.openTab("ai") }\n' > "$work/open.qml"
    driver=(--driver "$work/open.qml")
fi

# The clock of the session reads mid-afternoon, like the invented history.
export TZ="DEMO$(python3 -c 'import time; h = 15 - time.gmtime().tm_hour; h += 24 if h < -11 else 0; h -= 24 if h > 12 else 0; print("%+d" % -h)')"
export KWIN_WAYLAND_NO_PERMISSION_CHECKS=1 KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1
export QT_QPA_PLATFORMTHEME=kde XDG_CURRENT_DESKTOP=KDE KDE_FULL_SESSION=true KDE_SESSION_VERSION=6 LANG=vi_VN.UTF-8
status=0
bash "$session" --source "$tree" --out "$out" --widget island --layout single "${driver[@]}" \
    --run "$work/run-$scene-$theme.sh" --timeout "${TIMEOUT:-200}" --keep > "$work/$scene-$theme.log" 2>&1 || status=$?
grep -E 'Error|TIMEOUT|never|not on screen|recorded|INNER' "$work/$scene-$theme.log" | head -20 || true
if (( status != 0 )); then
    # The scene's own words end up in the session's kwin.log.
    for log in "$work/$scene-$theme.log" "$out/kwin.log"; do
        [[ -f $log ]] || continue
        echo "--- exit $status; last lines of $log" >&2
        tail -n 15 "$log" | cut -c1-300 >&2
    done
fi
exit "$status"
