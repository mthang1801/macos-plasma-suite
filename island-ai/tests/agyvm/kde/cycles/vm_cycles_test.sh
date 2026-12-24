#!/usr/bin/env bash
# What vm-cycles leaves in its work folder. No VM: the programs that need one,
# or a real ISO and disk, are stand-ins first on PATH. Needs a writable /dev/kvm,
# which vm-cycles asks for before anything else.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/vm-cycles-test.XXXXXXXX")
trap 'rm -r -- "$tmp"' EXIT

failures=0
fail() {
    echo "FAIL $*" >&2
    failures=$((failures + 1))
}

bin="$tmp/bin"
mkdir "$bin"
stub() {
    printf '#!/usr/bin/env bash\n%s\n' "$2" >"$bin/$1"
    chmod +x "$bin/$1"
}
stub blkid 'echo ISLAND43'
stub sha256sum 'echo "181fe3e265fb5850c929f5afb7bdca91bb433b570ef39ece4a7076187435fdab  -"'
# The host has to have the memory only for a real VM.
stub awk 'case "$*" in *MemAvailable*) exit 0 ;; esac
exec /usr/bin/awk "$@"'
stub isoinfo 'echo "${*: -1}" >>"$STUB_PID.iso"
[[ ${STUB_MODE:?} != noiso ]] || { [[ $* != */initrd ]] || exit 1; }
head -c 4096 /dev/zero'
stub qemu-system-x86_64 'echo $$ >"$STUB_PID"
case ${STUB_MODE:?} in
    pass) printf "PSS_BASE 1\nFINISHED PASS\n" >status ;;
    fail) printf "PSS_BASE 1\nFINISHED FAIL\n" >status ;;
    dies) printf "HOOK\n" >status; exit 1 ;;
    hang) printf "PSS_BASE 1\n" >status ;;
    slow)
        # Takes 2 s to end, as a real VM may.
        trap '\''kill $!; sleep 2; exit 0'\'' TERM
        printf "PSS_BASE 1\n" >status
        sleep 30 &
        wait
        ;;
esac
exec sleep 30'

# $1 name of the work folder
work() {
    mkdir -p "$tmp/$1/overlay/fixture/plasmoids/island/contents/ui"
    : >"$tmp/$1/overlay/fixture/plasmoids/island/contents/ui/TrialChat.qml"
    printf '#!/bin/sh\n' >"$tmp/$1/overlay/fixture/broker"
    chmod +x "$tmp/$1/overlay/fixture/broker"
    printf 'cycles="${CYCLES:-3}"\n' >"$tmp/$1/guest"
    : >"$tmp/disk"
    : >"$tmp/iso"
}

# $1 case, rest: what runs before vm-cycles
run() {
    local name=$1
    shift
    STUB_MODE=$name STUB_PID="$tmp/$name.pid" PATH="$bin:$PATH" \
        "$@" "$here/vm-cycles" --work "$tmp/$name" --disk "$tmp/disk" --iso "$tmp/iso" >"$tmp/$name.out" 2>&1
}

# $1 case, $2 whether the guest wrote a status
left() {
    local f pid
    for f in kernel initrd baseinit; do
        [[ ! -e "$tmp/$1/$f" ]] || fail "$1: $f is left"
    done
    [[ $2 == nostatus || -s "$tmp/$1/status" ]] || fail "$1: status is gone"
    [[ -f "$tmp/$1/guest" && -d "$tmp/$1/overlay" ]] || fail "$1: what prep-cycles made is gone"
    if [[ -f "$tmp/$1.pid" ]]; then
        pid=$(<"$tmp/$1.pid")
        if kill -0 "$pid" 2>/dev/null; then
            fail "$1: the VM stand-in still runs"
            kill "$pid" 2>/dev/null || :
        fi
    fi
}

for name in pass fail dies noiso; do
    work "$name"
    rc=0
    run "$name" || rc=$?
    want=1
    [[ $name != pass ]] || want=0
    [[ $((rc != 0)) == "$want" ]] || fail "$name: exit $rc: $(tail -3 "$tmp/$name.out")"
    state=status
    [[ $name != noiso ]] || state=nostatus
    left "$name" "$state"
done

for signal in INT TERM HUP; do
    work hang
    rm -f -- "$tmp/hang.pid" "$tmp/hang/status"
    # A background job starts with INT ignored, which no trap can undo.
    STUB_MODE=hang STUB_PID="$tmp/hang.pid" PATH="$bin:$PATH" env --default-signal=INT,TERM,HUP \
        "$here/vm-cycles" --work "$tmp/hang" --disk "$tmp/disk" --iso "$tmp/iso" >"$tmp/hang.out" 2>&1 &
    job=$!
    for ((i = 0; i < 100; i++)); do
        [[ -s "$tmp/hang/status" ]] && break
        sleep 0.1
    done
    [[ -s "$tmp/hang/initrd" ]] || fail "$signal: the run did not start: $(tail -3 "$tmp/hang.out")"
    kill -s "$signal" "$job"
    rc=0
    wait "$job" || rc=$?
    ((rc != 0)) || fail "$signal: exit 0"
    left hang status
done

# A second signal while the first one is cleaning up, as Ctrl-C pressed twice.
for signal in INT TERM HUP; do
    work slow
    rm -f -- "$tmp/slow.pid" "$tmp/slow/status"
    STUB_MODE=slow STUB_PID="$tmp/slow.pid" PATH="$bin:$PATH" env --default-signal=INT,TERM,HUP \
        "$here/vm-cycles" --work "$tmp/slow" --disk "$tmp/disk" --iso "$tmp/iso" >"$tmp/slow.out" 2>&1 &
    job=$!
    for ((i = 0; i < 100; i++)); do
        [[ -s "$tmp/slow/status" ]] && break
        sleep 0.1
    done
    kill -s "$signal" "$job"
    # Past the 1 s sleep of the poll loop, so that the clean-up is waiting.
    sleep 1.5
    kill -s "$signal" "$job" 2>/dev/null || fail "$signal twice: ended before the VM stand-in did"
    wait "$job" || :
    left slow status
done

# Files of these names from before, perhaps cut short by a SIGKILL, are not used.
work pass
rm -f -- "$tmp/pass.pid" "$tmp/pass.pid.iso"
echo stale >"$tmp/pass/kernel"
echo stale >"$tmp/pass/baseinit"
run pass || fail "stale files: the run failed: $(tail -3 "$tmp/pass.out")"
[[ $(wc -l 2>/dev/null <"$tmp/pass.pid.iso" || echo 0) == 2 ]] || fail "stale files: kernel and initrd were not extracted anew"
left pass status

if ((failures)); then
    echo "vm_cycles_test: $failures failure(s)" >&2
    exit 1
fi
echo "vm_cycles_test: kernel, initrd and baseinit are gone after a pass, a failure and INT, TERM and HUP, also sent twice; status stays; old files are not reused"
