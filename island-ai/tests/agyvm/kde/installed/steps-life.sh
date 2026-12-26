# shellcheck shell=bash
# Group A: the life of the helper and the CLI.
# shellcheck disable=SC2034,SC2016

# The product put on as its user does it. Other groups use it too.
install_product() {
    [[ -z ${PREPARE_FAILED:-} ]] || { fail "prepare:$PREPARE_FAILED"; return 1; }
    local began=$SECONDS
    setup || { fail setup-exit; return 1; }
    said "Island AI is switched on" || { fail no-success-line; return 1; }
    shell_back || { fail no-panel; return 1; }
    N=$((SECONDS - began))
}

step_life_install() { install_product; }
step_life_qml_errors() { check_qml; }

step_life_first_start() {
    [[ -f $DATA/systemd/user/$UNIT ]] || { fail unit-not-in-data-folder; return 1; }
    activatable || { fail name-not-activatable; return 1; }
    [[ -z $(helper_processes) && -z $(cli_pids) ]] || { fail process-before-first-use; return 1; }
    local began
    began=$(now_ms)
    open_ready || { fail "not-ready:$(state_of .phase):$(state_of .trouble)"; return 1; }
    N=$(($(now_ms) - began))
    helper_runs || { fail no-helper; return 1; }
}

# Asks a slow question, closes the tab, takes "Mở".
closed_answer() { # tag
    local before
    before=$(notified)
    new_chat || { fail no-new-chat; return 1; }
    if [[ $1 == q-control ]]; then
        no_popup || { fail stale-popup; return 1; }
    fi
    send "$1 [slow=6]" && wait_for 30 begun "$1" || { fail not-started; return 1; }
    close_tab || { fail not-closed; return 1; }
    wait_for 40 more_notified_than "$before" || { fail no-notification; return 1; }
    nap 3
    N=$(($(notified) - before))
    ((N == 1)) || { fail notifications; return 1; }
    one_notification "$before" || { fail notification-words; return 1; }
    if [[ $1 == q-dnd ]]; then
        picture "$T/pictures/do-not-disturb.png" || { fail no-dnd-picture; return 1; }
        quiet_now || { fail popup-or-not-inhibited; return 1; }
    elif [[ $1 == q-control ]]; then
        dnd_off && wait_for 10 popup_seen || { fail no-control-popup; return 1; }
    fi
    ui_soon notify || { fail no-open-action; return 1; }
    wait_for 20 state_is '.expanded and .activeTab == "ai" and .tab' || { fail not-opened; return 1; }
    answered "$1" 20 || { fail answer-missing; return 1; }
}

step_life_answer_closed() { closed_answer q-closed; }

step_life_close_no_start() {
    open_ready || { fail not-ready; return 1; }
    local since starts
    stop_helper || { fail did-not-stop; return 1; }
    since=$(date +%s.%6N)
    nap 5
    helper_stopped || { fail started-with-tab-open; return 1; }
    close_tab || { fail not-closed; return 1; }
    nap 5
    starts=$(journalctl --user -b --since "@$since" -o cat --no-pager 2>/dev/null) || { fail no-journal; return 1; }
    N=$(grep -Ec 'Start(ing|ed) macos-island-ai\.service' <<<"$starts")
    [[ $N == 0 ]] && helper_stopped || { fail started-on-close; return 1; }
}

kill_helper() {
    local pid
    pid=$(helper_pid)
    [[ $pid =~ ^[1-9][0-9]*$ && $pid == "${1:-$pid}" ]] &&
        systemctl --user kill --signal=KILL --kill-whom=main "$UNIT" &&
        echo "$pid" >>"$XDG_RUNTIME_DIR/trial-kills"
}

again() { # tag, turn
    open_ready && send "$1" && answered "$1" 45 "${2:-1}"
}

step_life_kill_turn() {
    new_chat || { fail no-new-chat; return 1; }
    send "q-kill [slow=30]" && wait_for 30 begun q-kill || { fail not-started; return 1; }
    kill_helper || { fail no-kill; return 1; }
    wait_for 10 helper_stopped || { fail still-running; return 1; }
    nap 5
    helper_stopped || { fail restarted-by-itself; return 1; }
    N=$(cli_pids | grep -c .)
    ((N == 0)) || { fail cli-left; return 1; }
    wait_for 15 state_is '.phase != "streaming" and .phase != "connecting"' || { fail "stuck:$(state_of .phase)"; return 1; }
    note "life.kill-turn: tab says phase=$(state_of .phase) strip=$(state_of .strip) note=$(state_of .note)"
    again q-kill2 2 || { fail no-answer-after; return 1; }
    count_is "q-kill [slow=30]" 1 && ui_soon click name=aiHeaderHistory &&
        wait_for 10 rows_match "q-kill [slow=30]" && close_history ||
        { fail q-kill-not-in-history; return 1; }
}

# Ended, or waiting for its parent to take note.
dead() { [[ $(ps -o stat= -p "$1") == @(|Z*) ]]; }

# The CLI alone is killed while nothing is asked of it, as the OOM killer does
# under OOMPolicy=continue. The next message is answered. N: messages lost.
step_life_cli_died() {
    new_chat && send q-died1 && answered q-died1 45 || { fail no-answer; return 1; }
    local old
    old=$(cli_pids | head -n 1)
    [[ -n $old ]] || { fail no-cli-to-kill; return 1; }
    expect_transport cli-died && kill "$old" || { fail no-kill; return 1; }
    wait_for 15 dead "$old" || { fail cli-stays; return 1; }
    nap 5
    send q-died2 || { fail not-sent; return 1; }
    if ! answered q-died2 60 2; then
        N=1
        note "life.cli-died: after the CLI died the tab says phase=$(state_of .phase) trouble=$(state_of .trouble) strip=$(state_of .strip)"
        fail first-message-lost
        return 1
    fi
    N=0
}

step_life_kill_record() {
    new_chat || { fail no-new-chat; return 1; }
    wait_for 20 state_is '.canRecord' || { fail no-microphone; return 1; }
    ui_soon click name=aiMic || { fail no-mic-button; return 1; }
    wait_for 20 state_is '.recording' || { fail not-recording; return 1; }
    nap 2
    kill_helper || { fail no-kill; return 1; }
    wait_for 20 state_is '.recording == false' || { fail still-recording; return 1; }
    N=$(pgrep -c -x pw-record)
    ((N == 0)) || { fail recorder-left; return 1; }
    again q-rec || { fail no-answer-after; return 1; }
}

EXPORTS=$HOME/island-export

# Opens the history and has the tab write everything to $EXPORTS/all.zip.
start_export() {
    open_ready || return 1
    ui_soon click name=aiHeaderHistory || return 1
    ui_soon click name=aiHeaderMore || return 1
    ui_soon click name=aiHistoryMenuDownloadAll || return 1
    nap 1
    ui_soon export "path=$EXPORTS/all.zip"
}

close_history() {
    ui click name=aiHeaderBack >/dev/null || true
    wait_for 5 state_is '.history == false'
}

step_life_kill_export() {
    rm -rf -- "$EXPORTS"
    mkdir -p "$EXPORTS"
    new_chat && send "q-big1 [big=450]" && answered q-big1 60 || { fail no-long-answer; return 1; }
    send "q-big2 [big=450]" && answered q-big2 60 2 || { fail no-long-answer; return 1; }
    local pid watcher
    pid=$(helper_pid)
    "$TRIAL" watch --signal stop --pid "$pid" --timeout 30 "$EXPORTS" &
    watcher=$!
    nap 1
    start_export || { kill "$watcher"; fail no-export-dialog; return 1; }
    wait "$watcher" || { fail nothing-written; return 1; }
    kill_helper "$pid" || { kill -CONT "$pid"; fail no-kill; return 1; }
    wait_for 10 helper_stopped || { fail still-running; return 1; }
    if [[ -e $EXPORTS/all.zip ]]; then
        unzip -tqq "$EXPORTS/all.zip" || { fail half-a-file; return 1; }
        note "life.kill-export: the file was whole when the helper was killed"
    fi
    N=$(find "$EXPORTS" -mindepth 1 ! -name all.zip | wc -l)
    ((N == 0)) || note "life.kill-export: left in the folder: $(find "$EXPORTS" -mindepth 1 ! -name all.zip -printf '%f ')"
    nap 2
    ui state >/dev/null || { fail tab-gone; return 1; }
    note "life.kill-export: tab says state=$(ui exported | jq -r .state) phase=$(state_of .phase)"
    rm -rf -- "$EXPORTS"
    mkdir -p "$EXPORTS"
    close_history
    close_tab
    start_export || { fail no-export-after; return 1; }
    wait_for 30 unzip -tqq "$EXPORTS/all.zip" || { fail no-file-after; return 1; }
    close_history
}

# Puts a stand-in in place of agy as an updater does: a new file under the name.
replace_agy() { install -m 755 "$R/bin/$1" "$AGY.new" && mv -f -- "$AGY.new" "$AGY"; }

step_life_agy_replaced() {
    replace_agy agy
    stop_helper
    new_chat && send q-v1 && answered q-v1 45 || { fail no-answer; return 1; }
    count_is "Đáp q-v1 của agy 9.9.1" 1 || { fail wrong-version; return 1; }
    local old
    old=$(cli_pids)
    [[ $old =~ ^[1-9][0-9]*$ ]] && replace_agy agy-new || { fail no-replacement; return 1; }
    send q-v1b && answered q-v1b 45 2 || { fail no-answer-while-replaced; return 1; }
    [[ $(cli_pids) == "$old" ]] && count_is "Đáp q-v1b của agy 9.9.1" 1 || { fail run-changed; return 1; }
    stop_helper
    local began
    began=$(now_ms)
    new_chat && send q-v2 && answered q-v2 45 || { fail no-answer-new; return 1; }
    N=$(($(now_ms) - began))
    count_is "Đáp q-v2 của agy 9.9.2" 1 || { fail old-version-after-restart; return 1; }
    # A version that lacks an ability: refused, with its number.
    replace_agy agy-bad
    stop_helper
    new_chat && send q-v3 || { fail not-sent; return 1; }
    wait_for 45 state_is '.trouble == "check"' || { fail "not-refused:$(state_of .phase):$(state_of .trouble)"; return 1; }
    state_is '.title | contains("9.9.3")' || { fail version-not-named; return 1; }
    count_is "Đáp q-v3 " 0 || { fail answered-by-bad-version; return 1; }
    picture "$T/pictures/agy-refused.png"
    replace_agy agy
    stop_helper
    new_chat && send q-v4 && answered q-v4 45 || { fail no-answer-restored; return 1; }
}

fill_disk() { # KiB to leave; nothing stays if it cannot
    local free margin=8192 # KiB: ext4 needs blocks of its own, fallocate cannot take all
    free=$(df --output=avail -B1024 "$HOME" | tail -n 1)
    ((free > $1)) || return 1
    if (($1 > 0)); then
        fallocate -l $(((free - $1) * 1024)) "$FILLER" && return 0
    elif ((free <= margin)) || fallocate -l $(((free - margin) * 1024)) "$FILLER"; then
        # The rest as a program writes it, until there is no room.
        dd if=/dev/zero of="$FILLER.rest" bs=4k status=none 2>/dev/null
        dd if=/dev/zero of="$FILLER.probe" bs=64k count=1 status=none 2>/dev/null || return 0
    fi
    rm -f -- "$FILLER" "$FILLER".*
    return 1
}

disk_full() {
    N=$(df --output=avail -B1024 "$HOME" | tail -n 1 | tr -d ' ') && [[ $N == 0 ]]
}

step_life_disk_full() {
    new_chat && send q-disk0 && answered q-disk0 45 || { fail no-answer-before; return 1; }
    # BeginTurn needs space. Fill while the answer is on its way.
    send "q-full [slow=60] [big=64]" && wait_for 30 begun q-full 2 || { fail not-sent; return 1; }
    fill_disk 0 || { fail could-not-fill; return 1; }
    local problem=
    if ! disk_full || ! state_is '.phase == "streaming"' || ! answered q-full 90 2 || ! disk_full; then
        problem=no-answer-while-full
    elif ! count_is "Câu trả lời này chưa được lưu vào lịch sử." 1; then
        problem=missing-or-repeated-warning
    elif ! new_chat || ! send q-blocked || ! wait_for 20 state_is '.text == "q-blocked" and .refused == "history"'; then
        problem=draft-not-refused
    fi
    note "life.disk-full: $(ui state | jq -c '{phase,strip,refused}')"
    disk_full || problem=no-longer-full
    rm -f -- "$FILLER" "$FILLER".*
    [[ -z $problem ]] || { fail "$problem"; return 1; }
    wait_for 60 state_is '.phase != "streaming" and .phase != "connecting"' || { fail "stuck:$(state_of .phase)"; return 1; }
    shell_up || { fail plasma-down; return 1; }
    new_chat || { ui_soon click name=aiHeaderNew; }
    ask q-after || { fail "no-answer-after:$(state_of .phase):$(state_of .trouble)"; return 1; }
    ui_soon click name=aiHeaderHistory || { fail no-history; return 1; }
    wait_for 10 rows_match q-disk0 || { fail history-lost; return 1; }
    close_history
}

rows_match() { ui rows | jq -e --arg t "$1" 'any(.rows[]; contains($t))' >/dev/null; }

step_life_network() {
    new_chat && send "q-net1 [net]" && answered q-net1 45 || { fail no-answer; return 1; }
    count_is "mạng: ok" 1 || { fail no-network-to-begin-with; return 1; }
    net_down
    send "q-net2 [net]" && answered q-net2 45 2 || { fail no-answer-off; return 1; }
    count_is "mạng: fail" 1 || { fail network-still-there; return 1; }
    net_up
    send "q-net3 [net]" && answered q-net3 45 3 || { fail no-answer-on; return 1; }
    N=$(counted "mạng: ok")
    ((N == 2)) || { fail network-did-not-come-back; return 1; }
}

step_life_home_5000() {
    local many=$STATE/cli/.gemini/island/brain/island-many i
    stop_helper
    mkdir -p "$many" || { fail no-cli-home; return 1; }
    for ((i = 1; i <= 5000; i++)); do : >"$many/$i"; done
    local began
    began=$(now_ms)
    new_chat && send q-many && answered q-many 90 || { fail no-answer; rm -rf -- "$many"; return 1; }
    N=$(($(now_ms) - began))
    rm -rf -- "$many"
}

# The conversation of the CLI whose history has the word.
cli_id() { grep -l -- "$1" "$STATE"/cli/.gemini/island/conversations/*.db 2>/dev/null | head -n 1 | sed 's|.*/||; s|\.db$||'; }
cli_names() { find "$STATE/cli" -name "*$1*" 2>/dev/null | wc -l; }
no_cli_names() { [[ $(cli_names "$1") == 0 ]]; }

# Deletes the conversation TAG as the owner does; the history is left open.
delete_chat() {
    new_chat || { fail no-new-chat; return 1; }
    ui_soon click name=aiHeaderHistory || { fail no-history; return 1; }
    ui_soon row-more title="$1" || { fail no-row; return 1; }
    ui_soon press text=Xóa… || { fail no-delete-entry; return 1; }
    ui_soon click name=aiHistoryConfirmDelete || { fail no-confirm; return 1; }
    nap 3
    ! rows_match "$1" || { fail still-listed; return 1; }
}

step_life_delete_chat() {
    new_chat && send "q-del xoa" && answered q-del 45 || { fail no-answer; return 1; }
    local id before waiting
    id=$(cli_id q-del)
    [[ -n $id ]] || { fail no-copy-of-the-cli; return 1; }
    before=$(cli_names "$id")
    delete_chat q-del || return 1
    # The helper removes a copy only while no CLI runs: at the 30 idle minutes
    # (slow.release-30min) or at its next start, which is brought about here.
    waiting=$(cli_names "$id")
    close_history
    close_tab
    systemctl --user restart "$UNIT"
    wait_for 90 no_cli_names "$id" || { N=$(cli_names "$id"); fail names-left; return 1; }
    N=$(cli_names "$id")
    note "life.delete-chat: names of the conversation: $before before, $waiting while the CLI still ran, $N after the next start of the helper"
}

slept() { journalctl -k -b --since "@$1" -o cat --no-pager 2>/dev/null | grep -q 'suspend exit'; }

# The last step of the group: the machine may not come back from it.
step_life_suspend() {
    new_chat || { fail no-chat; return 1; }
    local sent
    sent=$(date +%s)
    send "q-susp [quiet=40]" || { fail not-sent; return 1; }
    wait_for 30 state_is '.phase == "streaming" or .phase == "connecting"' || { fail not-started; return 1; }
    wait_for 20 received_once q-susp 1 || { fail cli-not-started; return 1; }
    nap 5
    local before mode=mem
    before=$(date +%s)
    emit "ISLAND_NOTE life.suspend: going to sleep for 210 s"
    sudo rtcwake -m mem -s 210 || { mode=freeze && sudo rtcwake -m freeze -s 210; } || { fail no-suspend; return 1; }
    N=$(($(date +%s) - before))
    ((N >= 200)) || { fail short-sleep; return 1; }
    nap 3
    wait_for 20 slept "$before" || { fail never-slept; return 1; }
    note "life.suspend: mode=$mode asleep=$N"
    answered q-susp 150 || { fail "not-answered:$(state_of .phase):$(state_of .note)"; return 1; }
    N=$(($(date +%s) - sent))
    ((N > 180)) || { fail short-wall-time; return 1; }
    send q-wake && answered q-wake 45 2 || { fail no-answer-after; return 1; }
}

step_life_limits() {
    new_chat && send q-limits && answered q-limits 45 || { fail no-answer; return 1; }
    local shown setting
    shown=$(systemctl --user show "$UNIT" -p MemoryHigh -p MemoryMax -p TasksMax -p CPUQuotaPerSecUSec \
        -p OOMPolicy -p KillMode -p NoNewPrivileges -p UMask) || { fail no-unit; return 1; }
    printf '%s\n' "$shown"
    for setting in MemoryHigh=671088640 MemoryMax=1073741824 TasksMax=256 CPUQuotaPerSecUSec=500ms \
        OOMPolicy=continue KillMode=mixed NoNewPrivileges=yes UMask=0077; do
        grep -Fxq "$setting" <<<"$shown" || { fail unit-limits; return 1; }
    done
    jq -e '.useG1Credits == false' "$STATE/cli/.gemini/island/settings.json" >/dev/null || { fail credits; return 1; }
}

step_life_reopen() {
    new_chat && send "q-reopen [slow=12]" && wait_for 20 begun q-reopen || { fail not-started; return 1; }
    close_tab || { fail not-closed; return 1; }
    nap 3
    open_tab && wait_for 5 state_is '.phase == "streaming"' && begun q-reopen || { fail not-streaming; return 1; }
    answered q-reopen 30 || { fail incomplete; return 1; }
    count_is "part01 part02 part03 part04 part05 part06 part07 part08 part09 part10 part11 part12 Hết q-reopen." 1 &&
        count_is part 12 || { fail broken-stream; return 1; }
}

step_life_stop() {
    new_chat && send "q-stop [slow=40]" && wait_for 20 begun q-stop || { fail not-started; return 1; }
    state_is '.phase == "streaming"' && ui_quiet click name=aiSend &&
        wait_for 10 state_is '.phase == "ready"' || { fail not-stopped; return 1; }
    ui answer tag=q-stop | jq -e '.stopped and .heads == 1 and .ends == 0 and .turn == 1' >/dev/null ||
        { fail stopped-answer; return 1; }
    send q-next && answered q-next 45 2 || { fail no-answer-after; return 1; }
}

step_life_attachments() {
    local dir=$HOME/island-files
    mkdir -p "$dir"
    printf trial-note >"$dir/note.txt"
    printf %s iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII= |
        base64 -d >"$dir/pixel.png"
    new_chat && ui_soon attach "note=$dir/note.txt" "picture=$dir/pixel.png" &&
        wait_for 15 state_is '.staged == 2' || { fail not-staged; return 1; }
    send q-files && ui_soon click name=aiShareConfirm && answered q-files 45 || { fail files-not-sent; return 1; }
    count_is "Có 2 tệp." 1 && count_is "image=1 trial-note" 1 || { fail wrong-payload; return 1; }
}

step_life_model() {
    new_chat && send q-model && answered q-model 45 || { fail no-answer; return 1; }
    local model=gemini-4-helium
    [[ $(state_of .model) == gemini-4-hydrogen ]] || { fail unexpected-default; return 1; }
    ui_soon click name=aiModelChip && ui_soon model "value=$model" &&
        wait_for 20 state_is ".model == \"$model\" and .phase == \"ready\"" || { fail model-unchanged; return 1; }
    send q-helium && answered q-helium 45 2 && count_is "model=$model" 1 || { fail wrong-model; return 1; }
    # A fresh conversation cannot borrow the model from the old transcript.
    local old next
    old=$(helper_pid) && [[ $old =~ ^[1-9][0-9]*$ ]] && close_tab && stop_helper && new_chat &&
        next=$(helper_pid) && [[ $next =~ ^[1-9][0-9]*$ && $next != "$old" ]] ||
        { fail no-helper-restart; return 1; }
    send q-restored-model && answered q-restored-model 45 && [[ $(state_of .model) == "$model" ]] &&
        count_is "model=$model" 1 || { fail model-not-restored; return 1; }
}

step_life_disconnect() {
    new_chat && send q-before && answered q-before 45 && [[ -n $(cli_id q-before) ]] || { fail no-cli-copy; return 1; }
    ui_soon click name=aiHeaderSettings && ui_soon press "text=Ngắt kết nối" &&
        expect_transport disconnect && ui_soon click name=aiSignOutConfirm &&
        wait_for 30 state_is '.phase == "disconnected" and .words == "Cuộc trò chuyện vẫn còn trên máy. Kết nối lại để đọc và hỏi trong cuộc mới."' ||
        { fail not-disconnected; return 1; }
    [[ ! -e $STATE/cli ]] && run_gone || { fail cli-data-left; return 1; }
    ui_soon press "text=Kết nối lại" && open_ready && ui_soon click name=aiHeaderHistory &&
        ui_soon row title=q-before && wait_for 10 state_is '.readOnly and (.history | not)' &&
        wait_for 10 answer_in q-before 1 && count_is "Đáp q-before " 1 && count_is "Hết q-before." 1 ||
        { fail old-chat; return 1; }
    new_chat && send q-connected && answered q-connected 45 || { fail no-new-answer; return 1; }
}

step_life_three_deaths() {
    stop_helper && new_chat || { fail no-new-chat; return 1; }
    local start=$SECONDS i pid
    for i in 1 2 3; do
        send "q-crash$i" && answered "q-crash$i" 20 "$i" || { fail "no-answer-$i"; return 1; }
        pid=$(cli_pids)
        [[ $pid =~ ^[1-9][0-9]*$ ]] && expect_transport three-deaths && kill -KILL "$pid" && wait_for 10 run_gone || { fail "no-death-$i"; return 1; }
    done
    N=$((SECONDS - start))
    # An idle tab polls again when shown.
    ((N < 60)) && close_tab && open_tab && wait_for 15 state_is '.phase == "stopped" and .strip == "Gemini đã dừng nhiều lần liên tiếp."' ||
        { fail no-stop-after-three; return 1; }
    ui_soon press "text=Thử lại" && open_ready && send q-retry && answered q-retry 45 4 || { fail retry; return 1; }
}

step_life_emergency() {
    new_chat && send "q-mask [slow=30]" && wait_for 20 begun q-mask || { fail not-started; return 1; }
    systemctl --user mask --now --runtime "$UNIT" || { fail mask; return 1; }
    nap 5
    helper_stopped && [[ -z $(helper_processes) ]] && run_gone && state_is '.expanded and .tab and (.gone or .phase == "offline")' &&
        [[ $(systemctl --user show -p LoadState --value "$UNIT") == masked ]] || { fail still-running; return 1; }
    systemctl --user unmask --runtime "$UNIT" || { fail unmask; return 1; }
}
