#!/usr/bin/env bash
# Optional argument is the parent of the archived r9 and r10 runs.
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d "${TMPDIR:-/var/tmp}/island-journal.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
failed=0
: >"$work/kills"
: >"$work/transports"
: >"$work/absent"
judge() {
    awk -v files='/(TrialChat|AgentPanel)[.]qml' -v kills="$work/kills" -v transports="$work/transports" \
        -v absent="$work/absent" -f journal.awk >"$work/result"
    if grep -q '^FAIL ' "$work/result"; then actual=FAIL; else actual=PASS; fi
    if [[ $actual != "$1" ]]; then echo "FAIL $2 expected $1 got $actual"; failed=1; fi
}
check_stack() {
    local file=$1 pid=$2
    judge PASS clipboard <"$file"
    grep -q 'NOTE .*WaylandClipboard.*count=1' "$work/result" || { echo 'FAIL no clipboard count'; failed=1; }
    sed '/WaylandClipboardD1Ev/a\     #11 IslandMorphWindow::paint (libIsland.so)' "$file" >"$work/frame"
    judge FAIL island-frame <"$work/frame"
    sed "/Stack trace of thread $pid:/,\$d" "$file" >"$work/cut"
    judge FAIL cut <"$work/cut"
    sed "s/thread $pid:/thread 99999:/" "$file" >"$work/wrong"
    judge FAIL wrong-thread <"$work/wrong"
    sed 's/QThread4wait/QThread4work/g' "$file" >"$work/other"
    judge FAIL other-wait <"$work/other"
}
cat >"$work/stop" <<'STOP'
plasmashell[71]: up
Stopping plasma-plasmashell.service
plasma-plasmashell.service: State 'stop-sigterm' timed out. Aborting.
plasma-plasmashell.service: Killing process 71 (plasmashell) with signal SIGABRT.
systemd-coredump[81]: Process 71 (plasmashell) of user 1000 dumped core.
    Stack trace of thread 71:
    #9 _ZN7QThread4waitE14QDeadlineTimer (libQt6Core.so.6)
    #10 _ZN16WaylandClipboardD1Ev (libKF6GuiAddons.so.6)
    #14 main (/usr/bin/plasmashell)
    ELF object binary architecture: AMD x86-64
plasma-plasmashell.service: Main process exited, code=dumped, status=6/ABRT
plasma-plasmashell.service: Failed with result 'timeout'.
STOP
check_stack "$work/stop" 71
head -3 "$work/stop" >"$work/hang"
judge FAIL timeout <"$work/hang"
for app in plasmashell island-ai; do
    judge PASS "$app-dbus" <<<"${app}[71]: D-Bus call timed out"
done
for unit in plasma-plasmashell.service macos-island-ai.service; do
    judge FAIL "$unit-timeout" <<<"systemd[1486]: $unit: State 'start' timed out. Terminating."
    judge PASS "$unit-call" <<<"systemd[1486]: $unit: D-Bus call timed out"
    judge PASS "$unit-quoted" <<<"island-ai[71]: $unit: State 'start' timed out."
    judge PASS "$unit-quoted-source" <<<"plasmashell[71]: systemd[1486]: $unit: State 'start' timed out."
done
judge PASS other-unit <<<"systemd[1486]: other.service: State 'start' timed out."
journal='Dec 25 23:30:58.736265 localhost-live island-ai[5650]: session-failed=transport'
judge FAIL unplanned <<<"$journal"
judge FAIL oom <<<"macos-island-ai.service: A process of this unit has been killed by the OOM killer."
echo "5650 23:30:58.000000 cli-died" >"$work/transports"
judge PASS planned <<<"$journal"
judge FAIL extra <<<"$journal
$journal"
judge FAIL wrong-helper <<<"${journal/5650/5651}"
judge FAIL wrong-time <<<"${journal/23:30/22:30}"
# After the power cut: what the Plasma without the package says, and only that one.
said='error when loading applet "com.macosglass.island" QList("Error loading Applet: package com.macosglass.island does not exist.", "Could not find requested component: com.macosglass.island")'
at='Dec 25 23:55:55.533989 localhost-live'
line="$at plasmashell[1676]: $said"
counted_absent() {
    grep -qx "NOTE package absent after the power cut count=$1" "$work/result" || { echo "FAIL no count $1 of the absent package"; failed=1; }
}
judge FAIL absent-unplanned <<<"$line"
echo 1676 >"$work/absent"
judge PASS absent <<<"$line"
counted_absent 1
judge PASS absent-twice <<<"$line
$line"
counted_absent 2
judge FAIL absent-later-shell <<<"$line
${line/1676/2801}"
judge FAIL absent-other-error <<<"${line/does not exist./is not valid.}"
judge FAIL absent-more <<<"$line and more"
judge FAIL absent-other-applet <<<"${line//macosglass.island/macosglass.dock}"
judge FAIL absent-quoted <<<"$at island-ai[1676]: plasmashell[1676]: $said"
judge FAIL absent-qml <<<"$line
$at plasmashell[1676]: file:///x/com.macosglass.island/contents/ui/main.qml:3: TypeError"
judge FAIL absent-crash <<<"$line
$at systemd-coredump[9]: Process 1676 (plasmashell) of user 1000 dumped core."
: >"$work/absent"
if (($#)); then
    check_stack "$1/r9/setup4/boot1/journal.log" 12632
    check_stack "$1/r10/setup-a/boot1/journal.log" 10408
    printf '%s\n' 5480 5650 6107 >"$work/kills"
    cat >"$work/transports" <<'EVENTS'
3596 23:30:27.000000 disconnect
5650 23:30:58.000000 cli-died
9293 23:33:14.000000 three-deaths
9293 23:33:16.000000 three-deaths
9293 23:33:18.000000 three-deaths
EVENTS
    file=$1/r10/life-a/boot1/journal.log
    judge PASS life <"$file"
    { cat "$file"; echo "$journal"; } >"$work/extra"
    judge FAIL life-extra <"$work/extra"
    file=$1/r9/numbers5/boot1/journal.log
    echo "3669 21:37:03.000000 end_run" >"$work/transports"
    judge FAIL second-worker <"$file"
    echo "3669 21:37:09.000000 end_run" >>"$work/transports"
    judge PASS numbers <"$file"
    : >"$work/kills"
    : >"$work/transports"
    file=$1/r10/broken-a/boot2/journal.log
    judge FAIL cut-unplanned <"$file"
    echo 1676 >"$work/absent"
    judge PASS cut <"$file"
    counted_absent 1
    sed 's/plasmashell\[1676\]: error/plasmashell[2801]: error/' "$file" >"$work/later"
    judge FAIL cut-later-shell <"$work/later"
    sed 's/does not exist\./is not valid./' "$file" >"$work/other-error"
    judge FAIL cut-other-error <"$work/other-error"
    { cat "$file"; echo "${line/1676/2801}"; } >"$work/again"
    judge FAIL cut-again-later <"$work/again"
    sed '/error when loading applet/a\Dec 25 23:55:55.6 localhost-live plasmashell[1676]: file:///x/com.macosglass.island/contents/ui/main.qml:3: TypeError' \
        "$file" >"$work/qml"
    judge FAIL cut-qml <"$work/qml"
    : >"$work/absent"
fi
((failed)) || echo "journal: ok"
exit "$failed"
