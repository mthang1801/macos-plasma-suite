#!/usr/bin/env bash
# The Control Center in a real plasmashell on two screens while the Rust agent
# works, dies, hangs, restarts and lies. Usage: test_agent.sh AGENT_BINARY
# Nothing here touches the running desktop.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AGENT="${1:-}"
[ -x "$AGENT" ] || { echo "Usage: $0 AGENT_BINARY" >&2; exit 2; }
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"
resolve_bench_out agent-bench

cat > "$OUT_BASE/run.sh" <<'EOF'
set -u
cd "$BENCH_DIR"
FAILED=0
result() { echo "$1  $2" | tee -a result.txt; [ "$1" = PASS ] || FAILED=1; }

# A sleep blocker: PowerDevil does not run here.
cat > blocker.py <<'PY'
import sys
from gi.repository import Gio, GLib
NAME = "org.kde.Solid.PowerManagement.PolicyAgent"
PATH = "/org/kde/Solid/PowerManagement/PolicyAgent"
XML = f'<node><interface name="{NAME}"><property name="ActiveInhibitions" type="a(ssssu)" access="read"/><method name="Set"><arg type="s" direction="in"/></method></interface></node>'
apps = []
def value(): return GLib.Variant("a(ssssu)", [("sleep", a, "bench", "block", i) for i, a in enumerate(apps)])
def call(c, s, p, i, m, args, inv):
    apps[:] = [a for a in args.unpack()[0].split(",") if a]
    c.emit_signal(None, PATH, "org.freedesktop.DBus.Properties", "PropertiesChanged",
                  GLib.Variant("(sa{sv}as)", (NAME, {"ActiveInhibitions": value()}, [])))
    inv.return_value(None)
bus = Gio.bus_get_sync(Gio.BusType.SESSION)
bus.register_object(PATH, Gio.DBusNodeInfo.new_for_xml(XML).interfaces[0], call, lambda *a: value(), None)
Gio.bus_own_name_on_connection(bus, NAME, 0, None, None)
GLib.MainLoop().run()
PY
# An agent that says it is ready and publishes rubbish.
cat > liar.py <<'PY'
from gi.repository import Gio, GLib
XML = '<node><interface name="org.macosglass.Agent.Services1"><property name="Ready" type="b" access="read"/><property name="State" type="s" access="read"/><property name="LastError" type="s" access="read"/><method name="Refresh"/></interface></node>'
def get(c, sender, p, i, n):
    if n == "State":
        print(sender, flush=True)
    return GLib.Variant("b", True) if n == "Ready" else GLib.Variant("s", '{"ok": tru' if n == "State" else "")
bus = Gio.bus_get_sync(Gio.BusType.SESSION)
bus.register_object("/org/macosglass/Agent/Services", Gio.DBusNodeInfo.new_for_xml(XML).interfaces[0],
                    lambda *a: a[-1].return_value(None), get, None)
Gio.bus_own_name_on_connection(bus, "org.macosglass.Agent", 0, None, None)
GLib.MainLoop().run()
PY
# Longest time the UI thread was busy without a pause.
cat > stall.py <<'PY'
import sys, time
pid, stop = sys.argv[1], sys.argv[2]
import os
busy = lambda: int(open(f"/proc/{pid}/task/{pid}/schedstat").read().split()[0]) / 1e6
last_t, last, block, worst = time.monotonic(), busy(), 0.0, 0.0
while not os.path.exists(stop):
    time.sleep(0.005)
    now, b = time.monotonic(), busy()
    wall = (now - last_t) * 1000
    block = block + wall if b - last >= 0.75 * wall else 0.0
    worst = max(worst, block); last_t, last = now, b
print(f"{worst:.0f}")
PY
python3 -W ignore blocker.py & BLOCKER=$!

# Count the starts of the real probe.
PROBE="$HOME/.local/share/plasma/plasmoids/com.macosglass.controlcenter/contents/code/system_services_probe.py"
mv "$PROBE" "${PROBE%.py}_real.py"
printf 'import os, runpy\nopen("%s", "a").write("start\\n")\nrunpy.run_path(os.path.join(os.path.dirname(os.path.abspath(__file__)), "system_services_probe_real.py"), run_name="__main__")\n' "$BENCH_DIR/probe.log" > "$PROBE"
touch probe.log
probes() { wc -l < probe.log; }

block() { gdbus call --session -d org.kde.Solid.PowerManagement.PolicyAgent -o /org/kde/Solid/PowerManagement/PolicyAgent -m org.kde.Solid.PowerManagement.PolicyAgent.Set "$1" > /dev/null; }
shown() { grep "SERVICES .*screen=$1 " shell.log | tail -n 1 | sed 's/.*screen=[^ ]* //'; }
# until_shown SECONDS PATTERN: on both screens
until_shown() {
    local end=$(( $(date +%s%3N) + $1 * 1000 ))
    while ! { shown Virtual-0 | grep -q -- "$2" && shown Virtual-1 | grep -q -- "$2"; }; do
        [ "$(date +%s%3N)" -lt "$end" ] || { echo "      shown: $(shown Virtual-0) | $(shown Virtual-1)"; return 1; }
        sleep 0.05
    done
}
check() { local name="$1"; shift; if "$@"; then result PASS "$name"; else result FAIL "$name"; fi; }
SEQ=0
popup() { SEQ=$((SEQ + 1)); echo "$SEQ $1 $2" > cmd.tmp; mv cmd.tmp cmd; }
start_agent() { ./macosglass-agent >> agent.log 2>&1 & AGENT_PID=$!; }
stall_begin() { rm -f stall.stop; python3 stall.py "$BENCH_SHELL_PID" "$BENCH_DIR/stall.stop" > stall.txt & STALL=$!; }
stall_end() { touch stall.stop; wait "$STALL"; local ms; ms="$(cat stall.txt)"; echo "      longest UI block: $ms ms"; [ "$ms" -lt 50 ]; }

AGENT_PID="$BENCH_AGENT_PID"
check "both screens use the agent" until_shown 20 "agent=true"
sleep 8
before="$(probes)"
stall_begin
block "Alpha"; check "a change is shown within 1 s" until_shown 1 "apps=Alpha "
block ""; check "its end is shown within 1 s" until_shown 1 "apps= "
for n in $(seq 1 60); do block "Busy$n"; sleep 0.1; done
check "the last of many changes is shown" until_shown 1 "apps=Busy60 "
sleep 8
[ "$(probes)" -eq "$before" ] && result PASS "no probe is started while the agent works" || result FAIL "$(( $(probes) - before )) probes were started while the agent works"
check "no freeze while the agent works" stall_end

stall_begin
block "Beta"; kill -KILL "$AGENT_PID"; wait "$AGENT_PID" 2> /dev/null
check "agent killed: the probe takes over within 6 s" until_shown 6 "agent=false .*apps=Beta "
block ""; check "agent killed: no stale entry after 8 s" until_shown 8 "agent=false .*apps= "
start_agent
check "agent back" until_shown 5 "agent=true"
block "Gamma"; check "agent back: a change is shown within 1 s" until_shown 1 "agent=true .*apps=Gamma "
check "no freeze around the restart" stall_end

popup open Virtual-0; sleep 1.5; popup close Virtual-0; sleep 1
kill -STOP "$AGENT_PID"; block "Delta"
popup open Virtual-0
sleep 1
stall_begin
end=$(( $(date +%s) + 8 ))
until shown Virtual-0 | grep -q "agent=false .*apps=Delta "; do [ "$(date +%s)" -lt "$end" ] || break; sleep 0.1; done
shown Virtual-0 | grep -q "agent=false .*apps=Delta " && result PASS "agent hangs: the open popup falls back" || result FAIL "agent hangs: $(shown Virtual-0)"
sleep 20
check "no freeze while the agent hangs" stall_end
popup close Virtual-0
kill -KILL "$AGENT_PID"; wait "$AGENT_PID" 2> /dev/null

stall_begin
for n in $(seq 1 15); do start_agent; sleep 1.5; kill -KILL "$AGENT_PID"; wait "$AGENT_PID" 2> /dev/null; sleep 0.5; done
start_agent; block "Epsilon"
check "right after 15 restarts" until_shown 8 "agent=true .*apps=Epsilon "
check "no freeze during 15 restarts" stall_end

kill "$AGENT_PID"; wait "$AGENT_PID" 2> /dev/null
python3 -W ignore liar.py > liar.log & LIAR=$!
for n in $(seq 1 50); do [ "$(wc -l < liar.log)" -lt 2 ] || break; sleep 0.1; done
[ "$(wc -l < liar.log)" -ge 2 ] && result PASS "both screens have read the rubbish" || result FAIL "the rubbish was not read"
block "Zeta"
check "agent publishes rubbish: the probe is used" until_shown 8 "agent=false .*apps=Zeta "
kill "$LIAR"

grep -E "controlcenter.*(Error|undefined|loop|Unable)|AgentServices|DBusProperties|macosglass.Agent" shell.log | sort | uniq -c > qml-errors.txt
[ -s qml-errors.txt ] && { result FAIL "QML messages"; head -5 qml-errors.txt; } || result PASS "no QML message about the services"
kill -0 "$BENCH_SHELL_PID" && result PASS "plasmashell is alive" || result FAIL "plasmashell died"
kill "$BLOCKER"
exit "$FAILED"
EOF

"$SCRIPT_DIR/session.sh" --out "$OUT_BASE/s" --widget controlcenter --layout stacked --agent "$AGENT" \
    --driver "$SCRIPT_DIR/drivers/services.qml" --run "$OUT_BASE/run.sh" --timeout 240 --keep
RC=$?
echo "$OUT_BASE rc=$RC"
exit "$RC"
