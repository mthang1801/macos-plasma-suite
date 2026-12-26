# shellcheck shell=bash
# shellcheck disable=SC2034,SC2154  # vm and cut are run.sh's
# The host's side of a running guest. Sourced by run.sh and watch_test.sh, which
# have stop_vm.

# watch_guest STATUS LINES LIMIT: passes the guest's lines on to LINES as they
# come, until the VM $vm has ended or is stopped. Sets cut=1 on a power cut.
# After ISLAND_END the results are out: the guest gets END_GRACE seconds (60) to
# power off, which it may never do after a suspend.
watch_guest() {
    local status=$1 lines=$2 limit=$3 seen=0 line all alive=1 ended=0 grace=${END_GRACE:-60}
    local end=$((SECONDS + limit))
    while ((alive)); do
        sleep 1
        kill -0 "$vm" 2>/dev/null || alive=0 # one more look at what it said
        mapfile -t all < <(tr -d '\r' <"$status" | grep -a '^ISLAND_' || :)
        for line in "${all[@]:seen}"; do
            printf '%s\n' "$line" | tee -a "$lines"
            if [[ $line == ISLAND_POWEROFF ]]; then
                stop_vm # the power goes: nothing is flushed or shut down
                cut=1 alive=0
            elif [[ $line == ISLAND_END ]]; then
                ended=1 end=$((SECONDS + grace))
            fi
        done
        seen=${#all[@]}
        if ((alive && SECONDS >= end)); then
            if ((ended)); then
                echo "ISLAND_NOTE host: no power off $grace s after the end; the VM is stopped"
            else
                echo "ISLAND_NOTE host: no end after $limit s; the VM is stopped"
            fi | tee -a "$lines"
            alive=0
        fi
    done
}
