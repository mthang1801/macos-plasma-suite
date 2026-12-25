#!/usr/bin/env bash
# What run.sh, session.sh and network.sh do in each mode, with no VM and no
# network: run.sh on a copy of the tree with stand-in tools, the guest's scripts
# in a namespace with a made-up kernel command line. Needs /dev/kvm (run.sh
# looks at it, nothing opens it) and bwrap.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(realpath "$here/../../../../..")
top=$(mktemp -d /var/tmp/island-modes.XXXXXXXX)
trap 'rm -r -- "$top"' EXIT
failed=0
t=
bad() { echo "FAIL $t: $*"; failed=1; }
has() { grep -qF -- "$2" "$1" || bad "no '$2' in ${1##*/}"; }
hasnt() { ! grep -qF -- "$2" "$1" 2>/dev/null || bad "'$2' in ${1##*/}"; }
stub() { printf '#!/bin/bash\n%s\n' "$2" >"$1"; chmod +x "$1"; }

# The Go test holds the guest's total to the host's limit, which is this one.
t=limit
host=$(sed -n 's/^const hostLimit = \([0-9]*\) \* time\.Second$/\1/p' "$repo/island-ai/tests/agyvm/historyrun_test.go")
limit=$(sed -n '/== history-check ]]; then$/,/^fi$/s/^    limit=\([0-9]*\)$/\1/p' "$here/run.sh")
[[ -n $host && $limit == "$host" ]] || bad "run.sh stops at '$limit' s, historyrun_test.go says '$host'"
# The caller allows 170 s, and the script still has to report and clean up.
((host <= 160)) || bad "a limit of '$host' s leaves too little of the caller's 170"
has "$here/run.sh" '[[ $3 != history-check ]] || ((SECONDS < limit)) || break'

# run.sh
tree=$top/tree
mkdir -p "$tree/island-ai/tests/agyvm/kde" "$tree/island-ai/tests/baseline/render" "$tree/plasmoids" "$tree/scripts" "$top/bin" "$top/disk"
cp -r "$repo/island-ai/tests/agyvm/kde/." "$tree/island-ai/tests/agyvm/kde/"
cp -r "$repo/island-ai/ui" "$tree/island-ai/"
cp -r "$repo/plasmoids/island" "$tree/plasmoids/"
cp -r "$repo/shared" "$tree/"
cp "$repo/scripts/sync-shared.sh" "$tree/scripts/"
stub "$tree/island-ai/tests/baseline/render/fetch43.sh" 'touch "$RECORD/fetched"; mkdir -p "$1"; while read -r _ p; do touch "$1/$p"; done <"$SUMS"'
stub "$tree/island-ai/tests/agyvm/kde/media/make-samples.sh" 'mkdir -p "$1"'
# run.sh wants free memory before and while the VM runs. There is no VM here.
stub "$top/bin/awk" 'for a; do [[ $a == /proc/meminfo ]] && exit 0; done; exec /usr/bin/awk "$@"'
stub "$top/bin/blkid" 'echo ISLAND43'
stub "$top/bin/sha256sum" '[[ $* == *--check* ]] && exit 0; read -r h || :; echo "$h  -"'
stub "$top/bin/rpmkeys" ':'
stub "$top/bin/isoinfo" 'echo data'
# PREP: seconds that the preparation takes.
stub "$top/bin/go" '/usr/bin/sleep "${PREP:-0}"; while (($#)); do [[ $1 == -o ]] && touch "$2"; shift; done'
# DEAF: it does not end when asked to. CODE: it ends by itself with that error.
stub "$top/bin/qemu-system-x86_64" 'printf "%s\n" "$@" >"$RECORD/qemu"; pwd >"$RECORD/work"; cp -r overlay "$RECORD/overlay"; printf "%b" "$STATUS" >status
[[ -z ${DEAF:-} ]] || trap "" TERM
[[ -z ${CODE:-} ]] || { /usr/bin/sleep "$STAY"; exit "$CODE"; }
exec /usr/bin/sleep "$STAY"'
echo 181fe3e265fb5850c929f5afb7bdca91bb433b570ef39ece4a7076187435fdab >"$top/iso"
echo 93a2c733b736b700109b4efe9455e553fd97727d69f3dd3974cda0229b899a57 >"$top/agy"
touch "$top/disk/disk.img"
base='root=LABEL=ISLAND43 rw island.acp=isolated island.interactive=1 island.used=0'
tail='systemd.mask=serial-getty@ttyS0.service console=tty0 quiet'

# run NAME MODE [VAR=value...]: sets $rc, $out, $r (what qemu was given)
# script=NAME runs that copy of run.sh. within=N is the time limit of the caller.
run() {
    t=$1
    local mode=$2
    shift 2
    r=$top/$t
    mkdir "$r"
    rc=0
    env -i PATH="$top/bin:/usr/bin:/bin" HOME="$top" RECORD="$r" \
        SUMS="$tree/island-ai/tests/agyvm/kde/interactive/browser.sha256" STATUS= STAY=4 "$@" \
        ${within:+timeout -k 3 "$within"} \
        bash "$tree/island-ai/tests/agyvm/kde/interactive/${script:-run.sh}" "$top/iso" "$top/disk/disk.img" "$mode" >"$r/out" 2>&1 || rc=$?
    out=$r/out
    fixture=$r/overlay/fixture
    ui=$fixture/plasmoids/island/contents/ui
}
word() { grep -qxF -- "$1" "$r/qemu" || bad "qemu lacks the argument '$1'"; }
noword() { ! grep -qF -- "$1" "$r/qemu" || bad "qemu has '$1'"; }

run check check ISLAND_AGY="$top/agy" ISLAND_DEMO_FORGET=1 STATUS='ISLAND_TRIAL smoke-pass\nISLAND_TRIAL firefox\n'
[[ $rc == 0 ]] || bad "exit $rc: $(tail -3 "$out")"
has "$out" 'KDE trial PASS'
word "$base $tail"
word none
word user,id=nat,ipv6=off
word virtio-net-pci,netdev=nat
for f in agy ca.pem smoke browser; do [[ -e $fixture/$f ]] || bad "no $f"; done
[[ ! -e $fixture/history && ! -e $ui/AiHistoryDrive.qml ]] || bad 'the history driver is in a check run'
has "$ui/TrialChat.qml" 'readonly property bool smoke: true'
hasnt "$ui/TrialChat.qml" 'AiHistoryDrive'
[[ -e $r/fetched ]] || bad 'the browser was not fetched'
while read -r f; do [[ -f $ui/$f ]] || bad "the tab lacks $f"; done <"$repo/island-ai/ui/files.txt"

pass='ISLAND_TRIAL history step=delete ok\nISLAND_TRIAL history-pass\n'
run history history-check STATUS="$pass"
[[ $rc == 0 ]] || bad "exit $rc: $(tail -3 "$out")"
has "$out" 'KDE trial PASS'
has "$out" 'history step=delete ok'
word "$base island.demo=1 $tail"
word none
noword netdev
noword virtio-net
for f in agy ca.pem smoke browser samples; do [[ ! -e $fixture/$f ]] || bad "$f is in the guest"; done
[[ ! -e $r/fetched ]] || bad 'something was fetched'
[[ -e $fixture/history && -f $ui/AiHistoryDrive.qml ]] || bad 'no history driver'
has "$ui/TrialChat.qml" 'AiHistoryDrive {'
has "$ui/TrialChat.qml" 'readonly property bool smoke: false'
has "$ui/main.qml" 'onTriggered: root.openTab("ai")'

run forget history-check ISLAND_DEMO_FORGET=1 STATUS='ISLAND_TRIAL history step=open ok\nISLAND_TRIAL failed=history step=continue why=forgot\n'
[[ $rc != 0 ]] || bad 'a failed step passed'
word "$base island.demo=1 island.forget=1 $tail"
has "$out" 'failed=history step=continue why=forgot'
hasnt "$out" 'PASS'

run silent history-check STATUS='ISLAND_TRIAL history step=open ok\n' STAY=2
[[ $rc != 0 ]] || bad 'a run without a verdict passed'
has "$out" 'history step=open ok'
has "$out" 'KDE trial failed'

run blocked history-check STATUS='ISLAND_TRIAL blocked=41\n'
[[ $rc != 0 ]] || bad 'a blocked guest passed'
has "$out" 'blocked=41'

# A hung run ends within the time of the caller, however long the preparation
# took. Cut down for the test: the limit of run.sh from 160 s to 12, the
# caller's from 170 s to 17.
interactive=$tree/island-ai/tests/agyvm/kde/interactive
sed "s/^    limit=$host\$/    limit=12/" "$interactive/run.sh" >"$interactive/run-short.sh"
t=short
has "$interactive/run-short.sh" '    limit=12'
hung() { # NAME [VAR=value...]
    local name=$1 work
    shift
    within=17 script=run-short.sh run "$name" history-check STATUS='ISLAND_TRIAL history step=open ok\n' STAY=60 "$@"
    [[ $rc == 1 ]] || bad "exit $rc: $(tail -3 "$out")"
    has "$out" 'history step=open ok'
    has "$out" 'KDE trial failed'
    work=$(<"$r/work")
    [[ $work == /var/tmp/island-trial.* && ! -e $work ]] || { bad "the folder $work stays"; rm -r -- "$work"; }
}
hung slow PREP=8
hung deaf DEAF=1

run crash history-check STATUS='ISLAND_TRIAL history step=open ok\n' STAY=2 CODE=3
[[ $rc == 1 ]] || bad "exit $rc: $(tail -3 "$out")"
has "$out" 'history step=open ok'
has "$out" 'qemu ended with status 3'
has "$out" 'KDE trial failed'

run window demo STATUS='ISLAND_TRIAL history-pass\n' STAY=2
[[ $rc == 0 ]] || bad "exit $rc: $(tail -3 "$out")"
word "$base island.demo=1 $tail"
word gtk,gl=off
noword netdev
[[ ! -e $fixture/agy && ! -e $fixture/history && ! -e $fixture/smoke && ! -e $ui/AiHistoryDrive.qml ]] || bad 'wrong files for a window run'

# The guest's scripts. run.sh never ran them: here they meet a made-up machine.
g=$top/guest
mkdir -p "$g/bin"
log='echo "${0##*/} $*" >>/log'
for c in nm-online curl busctl pw-loopback pw-play journalctl nft systemctl chown dnf5 stty; do stub "$g/bin/$c" "$log"; done
stub "$g/bin/rpm" 'if [[ $* == *plasma-workspace* ]]; then echo 6.7.6; else echo 161.0; fi'
stub "$g/bin/systemd-detect-virt" 'echo kvm'
stub "$g/bin/sleep" ':'
stub "$g/bin/pgrep" 'echo 1'
stub "$g/bin/systemd-run" "$log"'; while (($#)) && [[ $1 != /run/island/probe ]]; do shift; done; "$@"'
stub "$g/firefox" "$log"'; exec /usr/bin/sleep 3'
stub "$g/probe" "$log"'; [[ $1 != history-run ]] || echo ISLAND_TRIAL history-pass'

# guest NAME SCRIPT UID CMDLINE [marker...]
guest() {
    t=$1
    local script=$2 uid=$3 cmdline=$4 marker
    shift 4
    r=$top/$t
    mkdir -p "$r/island/plasmoids/island" "$r/home"
    cp "$here/$script" "$g/probe" "$r/island/"
    for marker in "$@"; do touch "$r/island/$marker"; done
    echo "BOOT $cmdline" >"$r/cmdline"
    : >"$r/log"; : >"$r/serial"; : >"$r/tty"
    # A serial line keeps every write. A file would keep only the last one.
    mkfifo "$r/ttyS0"
    exec 9<>"$r/ttyS0"
    cat <&9 >"$r/serial" &
    local reader=$!
    rc=0
    echo 1 | timeout 30 bwrap --unshare-all --unshare-user --uid "$uid" --die-with-parent --ro-bind /usr /usr \
        --symlink usr/bin /bin --symlink usr/lib /lib --symlink usr/lib64 /lib64 --ro-bind /etc/ld.so.cache /etc/ld.so.cache \
        --proc /proc --ro-bind "$r/cmdline" /proc/cmdline --dev /dev --bind "$r/ttyS0" /dev/ttyS0 --bind "$r/tty" /dev/tty \
        --tmpfs /tmp --bind "$r/island" /run/island --bind "$r/home" /home/g --bind "$r/log" /log \
        --ro-bind "$g/bin" /stubs --ro-bind "$g/firefox" /usr/bin/firefox --clearenv \
        --setenv PATH /stubs:/usr/bin --setenv HOME /home/g --setenv XDG_RUNTIME_DIR /tmp --setenv XDG_SESSION_TYPE wayland \
        -- /usr/bin/bash "/run/island/$script" >"$r/out" 2>&1 || rc=$?
    /usr/bin/sleep 0.5
    kill "$reader"
    wait "$reader" || :
    exec 9>&-
    [[ $rc == 0 ]] || bad "exit $rc: $(tail -3 "$r/out") $(cat "$r/serial")"
}
real='root=LABEL=ISLAND43 rw island.acp=isolated island.interactive=1 island.used=0 quiet'
demo="$real island.demo=1"

guest s-check session.sh 1000 "$real" smoke
for c in nm-online curl firefox 'probe interactive'; do has "$r/log" "$c"; done
hasnt "$r/log" 'history-run'
has "$r/serial" 'ISLAND_TRIAL google'

guest s-manual session.sh 1000 "$real"
for c in nm-online curl firefox 'probe interactive'; do has "$r/log" "$c"; done
has "$r/serial" 'ISLAND_TRIAL consent'

guest s-history session.sh 1000 "$demo" history
for c in nm-online curl firefox; do hasnt "$r/log" "$c"; done
has "$r/log" 'probe interactive'
has "$r/log" 'probe history-run'
has "$r/log" 'journalctl -b -f -o cat --user-unit=plasma-plasmashell.service'
has "$r/log" 'com.macosglass.island'
hasnt "$r/serial" 'consent'
hasnt "$r/serial" 'ISLAND_TRIAL google'
has "$r/serial" 'ISLAND_TRIAL history-pass'

guest s-window session.sh 1000 "$demo"
for c in nm-online curl firefox history-run journalctl; do hasnt "$r/log" "$c"; done
has "$r/log" 'probe interactive'
hasnt "$r/serial" 'consent'

# The marker alone, on a real run, starts nothing of the scripted mode.
guest s-marker session.sh 1000 "$real" history
hasnt "$r/log" 'history-run'
has "$r/serial" 'ISLAND_TRIAL consent'

guest n-check network.sh 0 "$real"
has "$r/log" 'dnf5'
has "$r/serial" 'ISLAND_TRIAL firefox-installed'

guest n-demo network.sh 0 "$demo"
has "$r/log" 'nft'
has "$r/log" 'chown 1000 /dev/ttyS0'
hasnt "$r/log" 'dnf5'
has "$r/serial" 'ISLAND_TRIAL network'

# The real program as the sandboxed worker and as the follower of the journal.
t=probe
(cd "$repo/island-ai" && GOWORK=off GOPROXY=off CGO_ENABLED=0 go build -o "$top/probe" ./tests/agyvm)
worker() { # CMDLINE ARGV0 ARGS...: fd 1 is a socket, as the broker gives it
    echo "BOOT $1" >"$top/cmdline"
    shift
    python3 -I - "$top" "$@" <<'PY'
import json, socket, subprocess, sys
top, name, *args = sys.argv[1:]
ours, theirs = socket.socketpair()
bwrap = ["bwrap", "--unshare-all", "--unshare-user", "--uid", "1000", "--gid", "1000", "--die-with-parent",
         "--ro-bind", top + "/probe", name, "--dir", "/home/probe", "--dir", "/workspace", "--proc", "/proc",
         "--ro-bind", top + "/cmdline", "/proc/cmdline", "--dev", "/dev", "--clearenv", "--", name, *args]
p = subprocess.Popen(bwrap, stdin=subprocess.DEVNULL, stdout=theirs)
theirs.close()
ours.settimeout(10)
lines = ours.makefile("rw", encoding="utf-8")
seen = []
for line in lines:
    print(line, end="")
    event = json.loads(line) if line.startswith("{") else {}
    seen.append(event.get("Kind"))
    if event.get("Kind") == "ready":
        lines.write(json.dumps({"Kind": "send", "Text": "xin chào"}) + "\n")
        lines.flush()
    if event.get("Kind") == "done":
        break
ours.shutdown(socket.SHUT_RDWR)
code = p.wait(10)
print("exit", code)
PY
}
guestword='island.acp=isolated island.used=0'
worker "$guestword island.demo=1" /check x,x,x,x demo >"$top/worker" 2>&1 || bad "$(tail -3 "$top/worker")"
has "$top/worker" '"ready","Value":"gemini-4-hydrogen"'
has "$top/worker" '"done"'
has "$top/worker" 'exit 0'
worker "$guestword" /check x,x,x,x demo >"$top/real" 2>&1 || :
has "$top/real" 'exit 9'
hasnt "$top/real" 'ready'
worker "$guestword island.demo=1" /run/island/probe history-run >"$top/follow" 2>&1 || :
has "$top/follow" 'ISLAND_TRIAL failed=history step=open why=eof'
worker "$guestword" /run/island/probe history-run >"$top/follow" 2>&1 || :
has "$top/follow" 'exit 70'
hasnt "$top/follow" 'ISLAND_TRIAL'

for f in "$here"/{run,session,network,pre-pivot}.sh "$repo"/island-ai/ui/*.sh "$here"/../history-check/*.sh; do
    t=syntax
    bash -n "$f" || bad "$f"
done
((failed == 0)) && echo 'modes: all passed'
exit "$failed"
