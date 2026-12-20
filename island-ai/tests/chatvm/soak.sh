#!/usr/bin/env bash
# Invoked only by the private session inside the disposable target.
set -Eeuo pipefail
trap 'echo CHAT_FAIL soak-line "$LINENO"' ERR
[[ $EUID != 0 && $0 == /run/island/soak.sh && $(systemd-detect-virt --vm) == kvm ]]
grep -qw island.window=1 /proc/cmdline
grep -qw root=LABEL=ISLAND43 /proc/cmdline
case $1 in
    pilot) cycles=2; warmup=5; rest=3 ;;
    soak) cycles=100; warmup=120; rest=60 ;;
    *) exit 1 ;;
esac
echo "CHAT_PLAN $1 $cycles $(getconf CLK_TCK)"
# The observer and private bus are outside the AI group.
mkdir -p "$XDG_RUNTIME_DIR/systemd/user"
cat > "$XDG_RUNTIME_DIR/systemd/user/islandprobe.slice" <<'UNIT'
[Slice]
MemoryHigh=640M
MemoryMax=1G
TasksMax=256
CPUAccounting=true
UNIT
systemctl --user daemon-reload
systemctl --user start islandprobe.slice
cg=/sys/fs/cgroup$(systemctl --user show -p ControlGroup --value islandprobe.slice)
echo "CHAT_LIMITS $(<"$cg/memory.max") $(<"$cg/memory.high") $(<"$cg/pids.max")"
[[ $cg == */islandprobe.slice && $(<"$cg/memory.max") == 1073741824 &&
    $(<"$cg/memory.high") == 671088640 && $(<"$cg/pids.max") == 256 ]]
shell=$(pgrep -u "$UID" -x plasmashell)
kwin=$(pgrep -u "$UID" -x kwin_wayland)
[[ $shell =~ ^[0-9]+$ && $kwin =~ ^[0-9]+$ ]]
source_for() {
    if head -1 "/proc/$1/smaps_rollup" >/dev/null 2>&1; then echo smaps_rollup; else echo status; fi
}
sfile=$(source_for "$shell")
kfile=$(source_for "$kwin")
echo "CHAT_MEMORY $sfile $kfile"
sample() {
    local -a a b
    local time cpu mem
    read -r time _ </proc/uptime
    read -ra a <"/proc/$shell/stat"
    read -ra b <"/proc/$kwin/stat"
    cpu=$(awk '$1=="usage_usec"{print $2}' "$cg/cpu.stat")
    mem=$(awk '/^(Pss|VmRSS):/{print $2}' "/proc/$shell/$sfile" "/proc/$kwin/$kfile" | paste -sd ' ')
    echo "CHAT_STAT $time $cpu $(<"$cg/memory.current") $(<"$cg/pids.current") $((a[13]+a[14])) $((b[13]+b[14])) $mem"
}
empty() {
    for _ in {1..40}; do
        if [[ $(<"$cg/pids.current") == 0 ]] && ! pgrep -u "$UID" -x 'plasmawindowed|windowprobe' >/dev/null; then
            return
        fi
        sleep 0.05
    done
    echo CHAT_FAIL remaining
    exit 1
}
trial() {
    systemd-run --user --scope --quiet --slice=islandprobe.slice --property=CPUWeight=100 \
        /usr/bin/env GOMAXPROCS=2 /run/island/windowprobe software "$1"
    empty
}
sleep "$warmup"
empty
sample
sleep "$rest"
empty
sample
echo CHAT_STAGE cycles
for ((i=1;i<=cycles;i++)); do
    trial cycle
    if ((i%10==0 || i==cycles)); then sample; fi
done
echo CHAT_STAGE control
trial control
sample
echo "CHAT_STAGE $1"
systemd-run --user --scope --quiet --slice=islandprobe.slice --property=CPUWeight=100 \
    /usr/bin/env GOMAXPROCS=2 /run/island/windowprobe software "$1" &
service=$!
while kill -0 "$service" 2>/dev/null; do
    sample
    sleep 1
done
wait "$service"
empty
echo CHAT_STAGE idle
sample
sleep "$rest"
empty
sample
awk '$1=="max" || $1=="oom" || $1=="oom_kill" {if ($2!=0) exit 1}' "$cg/memory.events"
echo "CHAT_PEAK $(<"$cg/memory.peak") $(<"$cg/pids.peak")"
