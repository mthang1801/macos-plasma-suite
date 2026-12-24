#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

OUT_DIR=""
WIDGET="island"
LAYOUT="stacked"
PANEL_MODE="full"
DRIVER_FILE=""
RUN_SCRIPT=""
AGENT_FILE=""
HISTORY_FILE=""
SOURCE="${BENCH_SOURCE:-$REPO_ROOT}"
TIMEOUT_SEC=120
KEEP=0

usage() {
    echo "Usage: $0 --out DIR [--widget island|notifications|visualintelligence|controlcenter|dock|suite|bar|stock] [--layout stacked|swapped|side|single] [--panel full|short] [--driver FILE.qml] [--run SCRIPT] [--agent BINARY] [--history FILE] [--source DIR] [--timeout SEC] [--keep]" >&2
    exit 2
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --out) [ "$#" -ge 2 ] || usage; OUT_DIR="$2"; shift 2 ;;
        --widget) [ "$#" -ge 2 ] || usage; WIDGET="$2"; shift 2 ;;
        --layout) [ "$#" -ge 2 ] || usage; LAYOUT="$2"; shift 2 ;;
        --panel) [ "$#" -ge 2 ] || usage; PANEL_MODE="$2"; shift 2 ;;
        --driver) [ "$#" -ge 2 ] || usage; DRIVER_FILE="$2"; shift 2 ;;
        --run) [ "$#" -ge 2 ] || usage; RUN_SCRIPT="$2"; shift 2 ;;
        --agent) [ "$#" -ge 2 ] || usage; AGENT_FILE="$2"; shift 2 ;;
        --history) [ "$#" -ge 2 ] || usage; HISTORY_FILE="$2"; shift 2 ;;
        --source) [ "$#" -ge 2 ] || usage; SOURCE="$2"; shift 2 ;;
        --timeout) [ "$#" -ge 2 ] || usage; TIMEOUT_SEC="$2"; shift 2 ;;
        --keep) KEEP=1; shift ;;
        -h|--help) usage ;;
        *) echo "Unknown argument: $1" >&2; usage ;;
    esac
done

[ -n "$OUT_DIR" ] || { echo "Error: --out DIR is required" >&2; exit 2; }
case "$WIDGET" in island|notifications|visualintelligence|controlcenter|dock|suite|bar|stock) ;; *) echo "Error: invalid --widget '$WIDGET'" >&2; exit 2 ;; esac
case "$LAYOUT" in stacked|swapped|side|single) ;; *) echo "Error: invalid --layout '$LAYOUT'" >&2; exit 2 ;; esac
case "$PANEL_MODE" in full|short) ;; *) echo "Error: invalid --panel '$PANEL_MODE'" >&2; exit 2 ;; esac
[ -z "$DRIVER_FILE" ] || [ -f "$DRIVER_FILE" ] || { echo "Error: driver file not found: $DRIVER_FILE" >&2; exit 2; }
[ -z "$RUN_SCRIPT" ] || [ -f "$RUN_SCRIPT" ] || { echo "Error: run script not found: $RUN_SCRIPT" >&2; exit 2; }

[ -d "$SOURCE/plasmoids" ] || { echo "Error: no widgets in $SOURCE" >&2; exit 2; }
[ -z "$AGENT_FILE" ] || [ -x "$AGENT_FILE" ] || { echo "Error: agent not found: $AGENT_FILE" >&2; exit 2; }
[ -z "$HISTORY_FILE" ] || [ -f "$HISTORY_FILE" ] || { echo "Error: history file not found: $HISTORY_FILE" >&2; exit 2; }

PLUGIN_ID="com.macosglass.${WIDGET}"
PANEL_LOC="top"
PANEL_HEIGHT=32
if [ "$WIDGET" = "dock" ]; then
    PANEL_LOC="bottom"
    PANEL_HEIGHT=68
fi
# suite: every widget as install-suite.sh lays them out. bar: Top Bar, Control Center and Notification
# Center on each screen. stock: plain Plasma panels, for comparison.
INSTALL_TARGET="$WIDGET"
[ "$WIDGET" != "suite" ] || { INSTALL_TARGET="all"; PLUGIN_ID="com.macosglass.notifications"; }
[ "$WIDGET" != "bar" ] || { INSTALL_TARGET="all"; PLUGIN_ID="com.macosglass.topbar"; }
[ "$WIDGET" != "stock" ] || { INSTALL_TARGET=""; PLUGIN_ID="org.kde.plasma.digitalclock"; }

if [ -e "$OUT_DIR" ]; then
    [ -d "$OUT_DIR" ] || { echo "Error: --out path exists and is not a directory: $OUT_DIR" >&2; exit 2; }
    [ -z "$(ls -A "$OUT_DIR")" ] || { echo "Error: --out directory is not empty: $OUT_DIR" >&2; exit 2; }
else
    mkdir -p "$OUT_DIR" || exit 2
fi

DIR="$(cd "$OUT_DIR" && pwd)"

cleanup_scratch() {
    [ "$KEEP" -eq 0 ] || return 0
    [ -n "$DIR" ] || return 0
    python3 - "$DIR" <<'PYEOF'
import os, shutil, sys
base = sys.argv[1]
if not base or not os.path.isabs(base) or os.path.islink(base) or not os.path.isdir(base):
    sys.exit(0)
real_base = os.path.realpath(base)
for sub in ("home", "src", "run"):
    p = os.path.join(base, sub)
    if not os.path.lexists(p):
        continue
    if os.path.islink(p) or not os.path.isdir(p):
        print(f"skip cleanup (not a real dir): {p}", file=sys.stderr)
        continue
    if os.path.dirname(os.path.realpath(p)) != real_base:
        print(f"skip cleanup (escapes DIR): {p}", file=sys.stderr)
        continue
    shutil.rmtree(p)
PYEOF
}
trap cleanup_scratch EXIT

mkdir -p "$DIR/home" "$DIR/run" "$DIR/src" || exit 2
chmod 700 "$DIR/run" || exit 2
if [ -n "$HISTORY_FILE" ]; then
    HIST_DIR="$DIR/home/.local/share/macos-plasma-suite/history"
    mkdir -p "$HIST_DIR" || exit 2
    chmod 700 "$HIST_DIR" || exit 2
    cp "$HISTORY_FILE" "$HIST_DIR/history.db" || exit 2
    chmod 600 "$HIST_DIR/history.db" || exit 2
fi

cp -a "$SOURCE/plasmoids" "$SOURCE/shared" "$SOURCE/scripts" "$DIR/src/" || exit 2
cp "$SCRIPT_DIR/bus.conf" "$DIR/bus.conf" || exit 2
cp "$SCRIPT_DIR/kwin.js" "$DIR/kwin.js" || exit 2
: > "$DIR/cmd"
: > "$DIR/events.log"
: > "$DIR/windows.log"
: > "$DIR/shell.log"
: > "$DIR/kwin.log"

if [ -n "$DRIVER_FILE" ]; then
    # suite: the driver goes into the notifications widget; bar: into the Top Bar.
    DRIVER_WIDGET="$WIDGET"
    [ "$WIDGET" != "suite" ] || DRIVER_WIDGET="notifications"
    [ "$WIDGET" != "bar" ] || DRIVER_WIDGET="topbar"
    python3 - "$DIR/src/plasmoids/$DRIVER_WIDGET/contents/ui/main.qml" "$DRIVER_FILE" "$DIR" "$DRIVER_WIDGET" <<'PYEOF' || exit 2
import sys
main_path, driver_path, bench_dir, widget = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
SPECS = {
    "notifications": {
        "@PANEL_ITEM@": "root.compactInstance",
        "@RESOLVE_CALL@": "root.resolvePanelScreen()",
        "@OPEN_CALL@": "root.toggleDrawer(false)",
        "@SHORTCUT_CALL@": "root.toggleDrawer(true)",
        "@CLOSE_CALL@": "drawerWindow.closeDrawer()",
    },
    "dock": {
        "@PANEL_ITEM@": "root.fullRepresentationItem",
        "@RESOLVE_CALL@": "root.resolveDockScreen()",
        "@OPEN_CALL@": "root.toggleAppGridLauncher(false)",
        "@SHORTCUT_CALL@": "root.toggleAppGridLauncher(true)",
        "@CLOSE_CALL@": "appGridOverlay.closeOverlay()",
    },
    "visualintelligence": {
        "@PANEL_ITEM@": "root.compactInstance",
        "@RESOLVE_CALL@": "root.resolvePanelScreen()",
        "@OPEN_CALL@": "root.launchCapture(false)",
        "@SHORTCUT_CALL@": "root.launchCapture(true)",
        "@CLOSE_CALL@": "captureOverlay.closeOverlay()",
    },
}
with open(main_path, "r", encoding="utf-8") as f:
    main_src = f.read()
with open(driver_path, "r", encoding="utf-8") as f:
    driver_src = f.read()
driver_src = driver_src.replace("@BENCH_DIR@", bench_dir).replace("@WIDGET@", widget)
for k, v in SPECS.get(widget, {}).items():
    driver_src = driver_src.replace(k, v)
idx = main_src.rindex("}")
with open(main_path, "w", encoding="utf-8") as f:
    f.write(main_src[:idx] + "\n" + driver_src + "\n}\n")
PYEOF
fi

if [ "$WIDGET" = "visualintelligence" ]; then
    # A virtual output cannot be captured: answer every request as a finished monitor capture.
    printf '%s\n' 'print("{\"action\":\"capture\",\"ok\":true,\"mode\":\"monitor\",\"imagePath\":\"\",\"width\":0,\"height\":0}") if "capture" in __import__("sys").argv else print("{}")' \
        > "$DIR/src/plasmoids/visualintelligence/contents/code/vi_engine.py"
fi

HAS_RUN=0
if [ -n "$RUN_SCRIPT" ]; then
    cp "$RUN_SCRIPT" "$DIR/run-script.sh" || exit 2
    chmod +x "$DIR/run-script.sh" || exit 2
    HAS_RUN=1
fi

[ -z "$AGENT_FILE" ] || cp "$AGENT_FILE" "$DIR/macosglass-agent" || exit 2

OUTPUT_COUNT=2
[ "$LAYOUT" = "single" ] && OUTPUT_COUNT=1

SOCK_HASH="$(printf '%s-%s-%s' "$DIR" "$$" "$RANDOM" | cksum | awk '{print $1}')"
SOCK_NAME="wl-b-${SOCK_HASH}"
RUNTIME_DIR="/run/user/$UID"

cat > "$DIR/inner.sh" <<IEOF
#!/usr/bin/env bash
set -u
export KSCREEN_BACKEND_INPROCESS=1
BENCH_DIR="$DIR"
WIDGET="$WIDGET"
INSTALL_TARGET="$INSTALL_TARGET"
PLUGIN_ID="$PLUGIN_ID"
LAYOUT="$LAYOUT"
PANEL_MODE="$PANEL_MODE"
PANEL_LOC="$PANEL_LOC"
PANEL_HEIGHT="$PANEL_HEIGHT"
EXPECTED_WIDGETS="$OUTPUT_COUNT"
HAS_RUN="$HAS_RUN"

EXIT_FILE="\$BENCH_DIR/.exit_code"
record_exit() {
    printf '%s\n' "\$1" > "\$EXIT_FILE"
    exit "\$1"
}

[ -z "\$INSTALL_TARGET" ] || bash "\$BENCH_DIR/src/scripts/install.sh" "\$INSTALL_TARGET" > "\$BENCH_DIR/install.log" 2>&1 || {
    echo "INNER install.sh failed" >&2
    record_exit 2
}

list_outputs() {
    kscreen-doctor -o 2>/dev/null | sed -r 's/\x1b\[[0-9;]*m//g'
}

output_names() {
    list_outputs | awk '/^Output:/{print \$3}'
}

wait_for_outputs() {
    local want="\$1" i names count
    for i in \$(seq 1 40); do
        names="\$(output_names)"
        count="\$(printf '%s\n' "\$names" | awk 'NF{c++} END{print c+0}')"
        [ "\$count" -ge "\$want" ] && return 0
        sleep 0.25
    done
    return 1
}

apply_and_verify_layout() {
    local -a cmd=()
    local -a specs=()
    while [ "\$#" -gt 0 ]; do
        local name="\$1" pos="\$2" scale="\$3" prio="\$4"
        shift 4
        cmd+=("output.\${name}.position.\${pos}" "output.\${name}.scale.\${scale}" "output.\${name}.priority.\${prio}")
        specs+=("\${name}=\${pos}@\${scale}")
    done
    if ! kscreen-doctor "\${cmd[@]}" >> "\$BENCH_DIR/kscreen.log" 2>&1; then
        echo "INNER kscreen-doctor failed for layout \$LAYOUT" >&2
        record_exit 2
    fi
    local i last=""
    for i in \$(seq 1 40); do
        last="\$(python3 - "\${specs[@]}" <<'PYEOF'
import re, subprocess, sys
want = {}
for s in sys.argv[1:]:
    name, rest = s.split("=", 1)
    pos, scale = rest.split("@", 1)
    wx, wy = (int(v) for v in pos.split(",", 1))
    want[name] = (wx, wy, float(scale))
raw = subprocess.check_output(["kscreen-doctor", "-o"], stderr=subprocess.DEVNULL).decode("utf-8", "replace")
raw = re.sub(r"\x1b\[[0-9;]*m", "", raw)
got = {}
cur = None
for line in raw.splitlines():
    st = line.strip()
    m = re.match(r"^Output:\s+\d+\s+(\S+)", st)
    if m:
        cur = m.group(1)
        got[cur] = {"enabled": False, "x": None, "y": None, "scale": None}
        continue
    if not cur:
        continue
    if st == "enabled":
        got[cur]["enabled"] = True
    elif st.startswith("Scale:"):
        try:
            got[cur]["scale"] = float(st.split(":", 1)[1].strip())
        except ValueError:
            pass
    elif st.startswith("Geometry:"):
        mg = re.search(r"Geometry:\s+(-?\d+),(-?\d+)\s+(\d+)x(\d+)", st)
        if mg:
            got[cur]["x"] = int(mg.group(1))
            got[cur]["y"] = int(mg.group(2))
errs = []
for name, (wx, wy, ws) in want.items():
    g = got.get(name)
    if not g or not g["enabled"]:
        errs.append(f"{name}:missing/disabled")
    elif (g["x"], g["y"]) != (wx, wy):
        errs.append(f"{name}:pos={g['x']},{g['y']}!={wx},{wy}")
    elif g["scale"] is None or abs(g["scale"] - ws) > 0.01:
        errs.append(f"{name}:scale={g['scale']}!={ws}")
if errs:
    print(" ".join(errs))
    sys.exit(1)
PYEOF
)" && return 0
        sleep 0.25
    done
    echo "INNER layout \$LAYOUT did not take effect within 10s: \$last" >&2
    record_exit 2
}

wait_for_outputs "\$EXPECTED_WIDGETS" || {
    echo "INNER timed out waiting for outputs" >&2
    record_exit 2
}

if [ "\$LAYOUT" = "single" ]; then
    OUT0="\$(output_names | awk 'NF{print; exit}')"
    [ -n "\$OUT0" ] || { echo "INNER no single output found" >&2; record_exit 2; }
    apply_and_verify_layout "\$OUT0" "0,0" "1" "1"
else
    NAMES_RAW="\$(output_names)"
    printf '%s\n' "\$NAMES_RAW" | grep -qx "Virtual-0" || { echo "INNER missing Virtual-0: \$NAMES_RAW" >&2; record_exit 2; }
    printf '%s\n' "\$NAMES_RAW" | grep -qx "Virtual-1" || { echo "INNER missing Virtual-1: \$NAMES_RAW" >&2; record_exit 2; }
    case "\$LAYOUT" in
        stacked) apply_and_verify_layout Virtual-1 0,0 1 2 Virtual-0 0,1080 1.25 1 ;;
        swapped) apply_and_verify_layout Virtual-0 0,0 1.25 1 Virtual-1 0,1080 1 2 ;;
        side)    apply_and_verify_layout Virtual-1 0,0 1 2 Virtual-0 1920,0 1.25 1 ;;
    esac
fi

list_outputs > "\$BENCH_DIR/outputs.txt"

/usr/libexec/kactivitymanagerd > "\$BENCH_DIR/kactivitymanagerd.log" 2>&1 &
KA=\$!
sleep 1

ev() {
    gdbus call --session -d org.kde.plasmashell -o /PlasmaShell -m org.kde.PlasmaShell.evaluateScript "\$1" 2>&1
}

current_shell_pid() {
    if [ -s "\$BENCH_DIR/shell.pid" ]; then
        local p
        p="\$(tr -d '[:space:]' < "\$BENCH_DIR/shell.pid" 2>/dev/null)"
        case "\$p" in
            ''|*[!0-9]*) ;;
            *) printf '%s\n' "\$p"; return ;;
        esac
    fi
    printf '%s\n' "\${SH:-}"
}

cleanup() {
    local sh_pid="\$(current_shell_pid)"
    for pid in "\$sh_pid" "\${KA:-}" "\${BENCH_AGENT_PID:-}"; do
        if [ -n "\$pid" ] && kill -0 "\$pid" 2>/dev/null; then
            kill "\$pid" 2>/dev/null || true
            wait "\$pid" 2>/dev/null || true
        fi
    done
}
trap cleanup EXIT

multi_panel_js() {
    printf 'var a=panels(); for (var i=0;i<a.length;i++) a[i].remove(); for (var s=0;s<screenCount;s++){ var p=new Panel("org.kde.panel"); p.screen=s; p.location="top"; p.height=34; p.floating=false; %s.forEach(function(w){p.addWidget(w)}); } var d=new Panel("org.kde.panel"); d.screen=0; d.location="bottom"; d.height=68; d.addWidget("%s"); print("made on "+screenCount);' "\$1" "\$2"
}

if [ "\$WIDGET" = "suite" ]; then
    PANEL_JS="\$(multi_panel_js '["com.macosglass.topbar","org.kde.plasma.panelspacer","com.macosglass.island","org.kde.plasma.panelspacer","com.macosglass.visualintelligence","org.kde.plasma.systemtray","com.macosglass.controlcenter","com.macosglass.notifications"]' com.macosglass.dock)"
elif [ "\$WIDGET" = "stock" ]; then
    PANEL_JS="\$(multi_panel_js '["org.kde.plasma.kickoff","org.kde.plasma.panelspacer","org.kde.plasma.systemtray","org.kde.plasma.digitalclock"]' org.kde.plasma.icontasks)"
elif [ "\$WIDGET" = "bar" ]; then
    PANEL_JS='var a=panels(); for (var i=0;i<a.length;i++) a[i].remove(); for (var s=0;s<screenCount;s++){ var p=new Panel("org.kde.panel"); p.screen=s; p.location="top"; p.height=34; p.floating=false; ["com.macosglass.topbar","org.kde.plasma.panelspacer","com.macosglass.controlcenter","com.macosglass.notifications"].forEach(function(w){p.addWidget(w)}); } print("made on "+screenCount);'
elif [ "\$PANEL_MODE" = "short" ]; then
    PANEL_JS='var a=panels(); for (var i=0;i<a.length;i++) a[i].remove(); for (var s=0;s<screenCount;s++){ var p=new Panel("org.kde.panel"); p.screen=s; p.location="'"\$PANEL_LOC"'"; p.height='"\$PANEL_HEIGHT"'; p.floating=false; p.lengthMode="custom"; p.alignment="right"; p.minimumLength=600; p.maximumLength=600; p.addWidget("'"\$PLUGIN_ID"'"); } print("made on "+screenCount);'
else
    PANEL_JS='var a=panels(); for (var i=0;i<a.length;i++) a[i].remove(); for (var s=0;s<screenCount;s++){ var p=new Panel("org.kde.panel"); p.screen=s; p.location="'"\$PANEL_LOC"'"; p.height='"\$PANEL_HEIGHT"'; p.floating=false; p.addWidget("org.kde.plasma.panelspacer"); p.addWidget("'"\$PLUGIN_ID"'"); p.addWidget("org.kde.plasma.panelspacer"); } print("made on "+screenCount);'
fi

plasmashell --no-respawn > "\$BENCH_DIR/shell-setup.log" 2>&1 &
SH=\$!

MADE=0
for i in \$(seq 1 60); do
    kill -0 "\$SH" 2>/dev/null || { echo "INNER setup plasmashell died" >&2; record_exit 1; }
    if ev "\$PANEL_JS" | grep -q "made on "; then
        MADE=1
        break
    fi
    sleep 0.5
done
[ "\$MADE" -eq 1 ] || { echo "INNER failed to create panels" >&2; record_exit 2; }

sleep 2
kill "\$SH" 2>/dev/null || true
wait "\$SH" 2>/dev/null || true
SH=""

gdbus call --session -d org.kde.KWin -o /Scripting -m org.kde.kwin.Scripting.loadScript "\$BENCH_DIR/kwin.js" bench >/dev/null 2>&1
gdbus call --session -d org.kde.KWin -o /Scripting -m org.kde.kwin.Scripting.start >/dev/null 2>&1

# The run script may stop it and start another one.
if [ -x "\$BENCH_DIR/macosglass-agent" ]; then
    "\$BENCH_DIR/macosglass-agent" >> "\$BENCH_DIR/agent.log" 2>&1 &
    export BENCH_AGENT_PID=\$!
fi

QML_XHR_ALLOW_FILE_READ=1 plasmashell --no-respawn > "\$BENCH_DIR/shell.log" 2>&1 &
SH=\$!

COUNT_JS='var c=0; panels().forEach(function(p){ p.widgets().forEach(function(w){ if (w.type==="'"\$PLUGIN_ID"'") c++; }); }); print("COUNT="+c);'
WCOUNT=0
READY=0
for i in \$(seq 1 60); do
    kill -0 "\$SH" 2>/dev/null || { echo "INNER cold-start plasmashell died" >&2; record_exit 1; }
    COUT="\$(ev "\$COUNT_JS")"
    if printf '%s\n' "\$COUT" | grep -q "COUNT="; then
        WCOUNT="\$(printf '%s\n' "\$COUT" | sed -n 's/.*COUNT=\([0-9][0-9]*\).*/\1/p' | head -n 1)"
        if [ -n "\$WCOUNT" ] && [ "\$WCOUNT" -ge "\$EXPECTED_WIDGETS" ]; then
            READY=1
            break
        fi
    fi
    sleep 0.5
done

echo "INNER widgets=\$WCOUNT expected=\$EXPECTED_WIDGETS"
[ "\$READY" -eq 1 ] || { echo "INNER missing \$PLUGIN_ID widget (found \${WCOUNT:-0}, expected \$EXPECTED_WIDGETS)" >&2; record_exit 2; }

RUN_RC=0
if [ "\$HAS_RUN" -eq 1 ]; then
    export BENCH_SHELL_PID="\$SH"
    export BENCH_DIR
    bash "\$BENCH_DIR/run-script.sh"
    RUN_RC="\$?"
fi

SH="\$(current_shell_pid)"
kill -0 "\$SH" 2>/dev/null || { echo "INNER plasmashell died during session" >&2; record_exit 1; }
record_exit "\$RUN_RC"
IEOF
chmod +x "$DIR/inner.sh" || exit 2

env \
    -u WAYLAND_DISPLAY \
    -u DISPLAY \
    -u DBUS_SESSION_BUS_ADDRESS \
    -u QT_QPA_PLATFORM \
    -u XDG_DATA_HOME \
    -u XDG_CONFIG_HOME \
    -u XDG_CACHE_HOME \
    -u XDG_STATE_HOME \
    QT_FORCE_STDERR_LOGGING=1 \
    QT_LOGGING_RULES="kwin_scripting.debug=true;js.debug=true;qml.debug=true" \
    timeout -k 3 "$TIMEOUT_SEC" \
    bwrap \
        --ro-bind / / \
        --dev /dev \
        --dev-bind-try /dev/dri /dev/dri \
        --proc /proc \
        --tmpfs /tmp \
        --tmpfs /run \
        --dir "$RUNTIME_DIR" \
        --bind "$DIR/run" "$RUNTIME_DIR" \
        --bind "$DIR/home" "$HOME" \
        --bind "$DIR" "$DIR" \
        --unshare-net \
        --unshare-pid \
        --die-with-parent \
        --setenv XDG_RUNTIME_DIR "$RUNTIME_DIR" \
        --setenv ISLAND_BENCH_DIR "$DIR" \
        dbus-run-session --config-file="$DIR/bus.conf" -- \
        kwin_wayland --virtual --width 1920 --height 1080 --output-count "$OUTPUT_COUNT" \
            --no-lockscreen --no-global-shortcuts --socket "$SOCK_NAME" \
            --exit-with-session "bash $DIR/inner.sh" \
    2>&1 | awk -v kwin_log="$DIR/kwin.log" -v win_log="$DIR/windows.log" '
        {
            print $0 >> kwin_log;
            fflush(kwin_log);
            pos = index($0, "KWS t=");
            if (pos > 0) {
                line = substr($0, pos + 4);
                print line >> win_log;
                fflush(win_log);
            }
        }
    '
PS=("${PIPESTATUS[@]}")
BWRAP_RC="${PS[0]:-1}"

if [ -f "$DIR/.exit_code" ]; then
    INNER_RC="$(cat "$DIR/.exit_code" 2>/dev/null | tr -d '[:space:]')"
    [ -n "$INNER_RC" ] && exit "$INNER_RC"
fi
exit "$BWRAP_RC"
