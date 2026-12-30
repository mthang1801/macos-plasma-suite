# shellcheck shell=bash
# Group B: the tab in the desktop.
# shellcheck disable=SC2034,SC2016

step_desktop_install() { install_product; }
step_desktop_qml_errors() { check_qml; }

edit_pencil() {
    ui_soon hover "text=q-edit thứ hai" && ui_quiet click name=editMessage &&
        wait_for 10 state_is '.editStrip == "Đang sửa tin đã gửi" and .text == "q-edit thứ hai"'
}

edit_mark() {
    ui marks | jq -e '.users == [{"text":"q-edit thứ hai","marks":["Đã sửa"]},{"text":"q-fix thứ ba","marks":[]}]' >/dev/null
}

# Count other sessions too: a stray send need not have the same tag or an answer.
edit_prompts() { # folder, count before editing, original session
    local now
    now=$(awk 'END {print NR}' "$1"/*.db) || return 1
    N=$((now - $2))
    ((N == 1)) &&
        printf '%s\n' 'q-edit thứ hai' 'q-fix thứ ba' | cmp -s - "$1/$3.db"
}

step_desktop_edit() {
    local dir=$STATE/cli/.gemini/island/conversations id before old next
    local draft='.expanded and .tab and .shown and .text == "Tôi đang viết" and .editStrip == ""'
    new_chat && send "q-edit thứ hai" && answered q-edit 45 || { fail no-answer; return 1; }
    id=$(cli_id q-edit)
    [[ -n $id ]] && before=$(awk 'END {print NR}' "$dir"/*.db) || { fail no-session; return 1; }
    ui marks | jq -e '.users == [{"text":"q-edit thứ hai","marks":[]}]' >/dev/null || { fail premature-mark; return 1; }
    ui_soon type "text=Tôi đang viết" && wait_for 10 state_is "$draft" || { fail no-draft; return 1; }
    edit_pencil || { fail edit-not-open; return 1; }
    picture "$T/pictures/edit-strip.png" || { fail no-strip-picture; return 1; }
    ui_quiet type "text=q-fix thứ ba" && wait_for 10 state_is '.text == "q-fix thứ ba"' &&
        sudo "$TRIAL" key enter || { fail no-enter; return 1; }
    wait_for 45 answer_in q-fix 2 || { fail no-second-answer; return 1; }
    edit_prompts "$dir" "$before" "$id" && received_once q-fix 2 || { fail wrong-prompts; return 1; }
    wait_for 10 state_is "$draft" || { fail draft-not-restored; return 1; }
    wait_for 10 edit_mark || { fail wrong-mark; return 1; }
    picture "$T/pictures/edit-mark.png" && ship pictures || { fail no-mark-picture; return 1; }

    # Leave the page first so a surviving delegate cannot supply the mark.
    old=$(helper_pid) && [[ $old =~ ^[1-9][0-9]*$ ]] && close_tab && stop_helper && new_chat &&
        next=$(helper_pid) && [[ $next =~ ^[1-9][0-9]*$ && $next != "$old" ]] ||
        { fail no-helper-restart; return 1; }
    ui_soon click name=aiHeaderHistory && ui_soon row title=q-edit &&
        wait_for 20 answer_in q-edit 1 && answer_in q-fix 2 && wait_for 10 edit_mark ||
        { fail mark-not-restored; return 1; }
    wait_for 10 state_is "$draft" && edit_pencil || { fail no-second-edit; return 1; }
    sudo "$TRIAL" key esc && wait_for 10 state_is "$draft" || { fail escape-failed; return 1; }
    nap 1
    state_is "$draft" || { fail escape-failed; return 1; }
    edit_prompts "$dir" "$before" "$id" || { fail sent-on-escape; return 1; }
}

prompt_count() { # folder
    local files=("$1"/*.db)
    if [[ ! -e ${files[0]} ]]; then
        echo 0
        return 0
    fi
    awk 'END {print NR + 0}' "${files[@]}"
}

# Count all sessions too: a stray or duplicate send need not land in this chat.
queue_prompts() { # folder, count before step, session, expected lines...
    local dir=$1 before=$2 id=$3 now
    shift 3
    now=$(prompt_count "$dir") || return 1
    N=$((now - before))
    ((N == $#)) && [[ -f $dir/$id.db ]] &&
        printf '%s\n' "$@" | cmp -s - "$dir/$id.db"
}

closed_delivered() { # folder, count before step
    local now
    now=$(prompt_count "$1") || return 1
    ((now > $2 + 1))
}

tab_is() { ui state | jq -e "$@" >/dev/null 2>&1; }
queue_is() { ui queue | jq -e "$@" >/dev/null 2>&1; }
answer_begun() { ui answer "tag=$1" | jq -e --argjson n "$2" '.heads + .live == 1 and .turn == $n' >/dev/null 2>&1; }

queue_msg() { # text, chat
    ui_soon type "text=$1" &&
        wait_for 10 tab_is --arg t "$1" --arg c "$2" \
            '.expanded and .tab and .shown and .chat == $c and .phase == "streaming" and .text == $t and (.stopButton | not) and .stopBeside' &&
        ui_soon click name=aiSend &&
        wait_for 10 tab_is --arg c "$2" '.expanded and .tab and .shown and .chat == $c and .text == "" and (.pending | not)'
}

queue_cleanup() {
    if state_is '.expanded == false'; then
        open_tab >/dev/null 2>&1 || return 0
    fi
    if state_is '.phase == "streaming"'; then
        if state_is '.stopBeside == true'; then
            ui_quiet click name=aiStopBeside || true
        else
            ui_quiet click name=aiSend || true
        fi
        wait_for 10 state_is '.phase != "streaming"' || true
    fi
    ui_quiet type "text=" || true
    for _ in 1 2 3 4 5; do
        queue_is '(.items | length) > 0' || break
        ui_quiet queue-cancel || break
        ui_quiet type "text=" || true
    done
    ui_quiet type "text=" || true
}

queue_flow() {
    local dir=$STATE/cli/.gemini/island/conversations before id chat
    local msg_a='q-qa [quiet=6] [slow=22]'
    local msg_b='q-qb chờ khi đóng'
    local msg_c='q-qc [slow=30]'
    local msg_d='q-qd [slow=16]'
    local msg_e='q-qe hủy bỏ'
    local draft='Bản nháp cũ'
    local restored="${msg_e}"$'\n\n'"${draft}"
    local held_jq='.held == true and (.items | length) == 2 and .items[0].text == $d and .items[0].status == "Chưa gửi" and .items[0].send == "Gửi" and .items[0].sendEnabled and .items[0].cancel == "Hủy" and .items[0].cancelEnabled and .items[1].text == $e and .items[1].status == "Chưa gửi" and .items[1].send == "" and (.items[1].sendEnabled | not) and .items[1].cancel == "Hủy" and .items[1].cancelEnabled'

    before=$(prompt_count "$dir") || { fail no-count; return 1; }
    new_chat || { fail no-new-chat; return 1; }
    state_is '.text == ""' || ui_soon type "text=" || { fail stale-draft; return 1; }
    wait_for 10 queue_is '.held == false and (.items | length) == 0' || { fail stale-queue; return 1; }

    # Slow A with quiet lead so the thinking header is visible before words arrive.
    send "$msg_a" || { fail no-send; return 1; }
    wait_for 30 state_is '.expanded and .tab and .shown and .phase == "streaming" and .chat != "" and .liveStatus == "Đang suy luận…"' ||
        { fail no-thinking; return 1; }
    chat=$(state_of .chat)
    id=$(cli_id q-qa)
    [[ -n $chat && -n $id ]] || { fail no-session; return 1; }
    queue_prompts "$dir" "$before" "$id" "$msg_a" && received_once q-qa 1 || { fail wrong-initial-prompts; return 1; }
    ui answer tag=q-qa | jq -e '.ends == 0' >/dev/null || { fail a-ended-early; return 1; }
    picture "$T/pictures/queue-thinking.png" || { fail no-thinking-picture; return 1; }

    # Enqueue B while A is busy and close the Island before B can be sent.
    queue_msg "$msg_b" "$chat" || { fail queue-not-cleared; return 1; }
    wait_for 10 queue_is --arg b "$msg_b" \
        '.held == false and (.items | length) == 1 and .items[0].text == $b and .items[0].status == "Đang chờ gửi" and .items[0].send == "" and (.items[0].sendEnabled | not) and .items[0].cancel == "Hủy" and .items[0].cancelEnabled' ||
        { fail not-waiting; return 1; }
    picture "$T/pictures/queue-waiting.png" || { fail no-waiting-picture; return 1; }
    tab_is --arg c "$chat" '.chat == $c and .phase == "streaming" and .text == ""' &&
        ui answer tag=q-qa | jq -e '.ends == 0' >/dev/null || { fail a-ended-before-close; return 1; }
    queue_prompts "$dir" "$before" "$id" "$msg_a" || { fail sent-before-close; return 1; }
    close_tab || { fail not-closed; return 1; }
    state_is '.expanded == false' && queue_prompts "$dir" "$before" "$id" "$msg_a" ||
        { fail sent-before-close; return 1; }
    nap 0.5
    picture "$T/pictures/queue-compact.png" || { fail no-compact-picture; return 1; }

    # Prove B reaches fake-agy exactly once while the Island stays closed.
    wait_for 45 closed_delivered "$dir" "$before" || { fail not-sent-while-closed; return 1; }
    state_is '.expanded == false' || { fail reopened-early; return 1; }
    nap 2
    state_is '.expanded == false' || { fail reopened-early; return 1; }
    queue_prompts "$dir" "$before" "$id" "$msg_a" "$msg_b" && received_once q-qb 2 ||
        { fail wrong-closed-prompts; return 1; }

    open_ready || { fail not-reopened; return 1; }
    tab_is --arg c "$chat" '.expanded and .tab and .shown and .chat == $c and .text == ""' ||
        { fail wrong-chat; return 1; }
    answered q-qa 30 1 || { fail a-not-answered; return 1; }
    answered q-qb 30 2 || { fail b-not-answered; return 1; }
    wait_for 10 queue_is '.held == false and (.items | length) == 0' || { fail stale-queue; return 1; }
    tab_is --arg c "$chat" '.chat == $c and .phase == "ready" and .liveStatus == ""' || { fail stale-status; return 1; }
    queue_prompts "$dir" "$before" "$id" "$msg_a" "$msg_b" || { fail wrong-closed-prompts; return 1; }

    # Slow C, queue D and E, keep an existing draft, then Stop via aiStopBeside.
    send "$msg_c" && wait_for 30 begun q-qc 3 || { fail no-third-start; return 1; }
    tab_is --arg c "$chat" '.chat == $c and .phase == "streaming"' &&
        ui answer tag=q-qc | jq -e '.ends == 0' >/dev/null &&
        queue_prompts "$dir" "$before" "$id" "$msg_a" "$msg_b" "$msg_c" ||
        { fail wrong-third-state; return 1; }
    queue_msg "$msg_d" "$chat" || { fail d-not-queued; return 1; }
    queue_msg "$msg_e" "$chat" || { fail e-not-queued; return 1; }
    wait_for 10 queue_is --arg d "$msg_d" --arg e "$msg_e" \
        '.held == false and (.items | length) == 2 and .items[0].text == $d and .items[0].status == "Đang chờ gửi" and .items[1].text == $e and .items[1].status == "Đang chờ gửi"' ||
        { fail two-not-waiting; return 1; }
    queue_prompts "$dir" "$before" "$id" "$msg_a" "$msg_b" "$msg_c" || { fail sent-before-stop; return 1; }
    ui_soon type "text=$draft" &&
        wait_for 10 tab_is --arg c "$chat" --arg t "$draft" \
            '.chat == $c and .phase == "streaming" and .text == $t and (.stopButton | not) and .stopBeside' &&
        ui answer tag=q-qc | jq -e '.ends == 0' >/dev/null || { fail no-draft-before-stop; return 1; }
    ui_soon click name=aiStopBeside || { fail no-stop-click; return 1; }
    wait_for 15 tab_is --arg c "$chat" '.chat == $c and .phase == "ready"' || { fail not-stopped; return 1; }
    ui answer tag=q-qc | jq -e '.stopped and .heads == 1 and .ends == 0 and .turn == 3' >/dev/null ||
        { fail not-stopped-answer; return 1; }

    # Both queued rows stay held as Chưa gửi and are not delivered automatically.
    wait_for 10 queue_is --arg d "$msg_d" --arg e "$msg_e" "$held_jq" || { fail not-held; return 1; }
    nap 2
    tab_is --arg c "$chat" --arg t "$draft" '.chat == $c and .phase == "ready" and .text == $t' ||
        { fail held-state-changed; return 1; }
    queue_is --arg d "$msg_d" --arg e "$msg_e" "$held_jq" || { fail not-held; return 1; }
    queue_prompts "$dir" "$before" "$id" "$msg_a" "$msg_b" "$msg_c" || { fail delivered-while-held; return 1; }
    picture "$T/pictures/queue-held.png" && ship pictures || { fail no-held-picture; return 1; }

    # Send head D once via Gửi, then cancel E before D finishes so E never sends.
    ui_soon queue-send "text=$msg_d" || { fail no-queue-send; return 1; }
    wait_for 30 answer_begun q-qd 4 || { fail head-not-sent; return 1; }
    queue_prompts "$dir" "$before" "$id" "$msg_a" "$msg_b" "$msg_c" "$msg_d" && received_once q-qd 4 ||
        { fail wrong-head-prompts; return 1; }
    tab_is --arg c "$chat" --arg t "$draft" '.chat == $c and .phase == "streaming" and .text == $t' &&
        ui answer tag=q-qd | jq -e '.ends == 0' >/dev/null || { fail head-ended-early; return 1; }
    wait_for 10 queue_is --arg e "$msg_e" \
        '.held == false and (.items | length) == 1 and .items[0].text == $e and .items[0].status == "Đang chờ gửi" and .items[0].send == "" and (.items[0].sendEnabled | not) and .items[0].cancel == "Hủy" and .items[0].cancelEnabled' ||
        { fail tail-not-waiting; return 1; }
    ui_soon queue-cancel "text=$msg_e" || { fail no-queue-cancel; return 1; }
    wait_for 10 queue_is '.held == false and (.items | length) == 0' || { fail cancel-not-cleared; return 1; }
    wait_for 10 tab_is --arg c "$chat" --arg t "$restored" '.chat == $c and .text == $t' ||
        { fail draft-not-restored; return 1; }

    answered q-qd 45 4 || { fail head-not-answered; return 1; }
    nap 2
    tab_is --arg c "$chat" --arg t "$restored" '.chat == $c and .phase == "ready" and .text == $t and .liveStatus == ""' ||
        { fail stale-after-cancel; return 1; }
    queue_is '.held == false and (.items | length) == 0' || { fail stale-queue; return 1; }
    queue_prompts "$dir" "$before" "$id" "$msg_a" "$msg_b" "$msg_c" "$msg_d" &&
        received_once q-qa 1 && received_once q-qb 2 && received_once q-qc 3 && received_once q-qd 4 ||
        { fail wrong-prompts; return 1; }
    ui_soon type "text=" && wait_for 10 tab_is --arg c "$chat" '.chat == $c and .phase == "ready" and .text == ""' ||
        { fail draft-not-cleared; return 1; }
}

step_desktop_queue() {
    local ok=0
    queue_flow && ok=1
    if ((!ok)); then
        picture "$T/pictures/queue-failed.png" && ship pictures
        queue_cleanup
    fi
    ((ok))
}

shell_script() { # JavaScript of the desktop's shell; prints what it prints
    busctl --user --json=short --timeout=60 call org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell evaluateScript s "$1" | jq -r '.data[0]'
}

islands() { ui --all state | jq -c 'map(select(.result.island))'; }
island_count_is() { [[ $(islands | jq length) == "$1" ]]; }

# A second panel with the Island on the screen that has none, then two_islands.
# The panel goes however that ends: every later step counts on one Island.
step_desktop_two_screens() {
    local screens panel ok=0
    screens=$(shell_script 'print(screenCount)' | tr -dc '0-9')
    [[ $screens == 2 ]] || { N=${screens:--}; fail one-screen-only; return 1; }
    panel=$(shell_script 'const at = panels().find(p => p.widgets("com.macosglass.island").length > 0).screen;
        const p = new Panel("org.kde.panel"); p.screen = at === 0 ? 1 : 0; p.location = "top"; p.height = 36;
        p.addWidget("org.kde.plasma.panelspacer"); p.addWidget("com.macosglass.island");
        p.addWidget("com.macosglass.islandtrial"); p.addWidget("org.kde.plasma.panelspacer"); print(p.id)' | tr -dc '0-9')
    [[ -n $panel ]] || { fail no-second-panel; return 1; }
    two_islands && ok=1
    ((ok)) || picture "$T/pictures/two-screens-failed.png"
    ui --all close >/dev/null
    shell_script "panels().filter(p => p.id === $panel).forEach(p => p.remove());" >/dev/null
    wait_for 20 island_count_is 1 || { ((!ok)) || fail second-panel-stays; return 1; }
    ((ok))
}
two_islands() {
    wait_for 30 island_count_is 2 || { fail second-island-missing; return 1; }
    [[ $(islands | jq '[.[].result.screen] | unique | length') == 2 ]] || { fail both-on-one-screen; return 1; }
    local first second
    first=$(islands | jq -r '.[0].driver')
    second=$(islands | jq -r '.[1].driver')
    # The one used last at the AI tab is the second.
    ui --on "$first" open >/dev/null && nap 2 && ui --on "$first" close >/dev/null
    ui --on "$second" open >/dev/null && wait_for 40 second_ready "$second" || { fail second-not-ready; return 1; }
    ui --on "$second" click name=aiHeaderNew >/dev/null || { fail no-new-chat; return 1; }
    local before
    before=$(notified)
    ui --on "$second" type "text=q-two [slow=6]" >/dev/null && nap 0.5 && ui --on "$second" click name=aiSend >/dev/null || { fail not-sent; return 1; }
    nap 2
    ui --on "$second" close >/dev/null
    wait_for 40 more_notified_than "$before" || { fail no-notification; return 1; }
    one_notification "$before" || { fail notification-words; return 1; }
    ui --on "$first" notify >/dev/null || { fail no-open-action; return 1; }
    nap 4
    local open
    open=$(islands | jq -c '[.[] | select(.result.expanded) | .driver]')
    N=$(jq length <<<"$open")
    picture "$T/pictures/two-screens.png"
    ((N == 1)) || { fail islands-opened; return 1; }
    answered q-two 30 1 "$second" || { fail answer-missing; return 1; }
    [[ $open == "[\"$second\"]" ]] || { fail not-the-last-used; return 1; }
}
second_ready() { ui --on "$1" state | jq -e '.expanded and .tab and .phase == "ready"' >/dev/null; }

observe_popups() {
    local id
    id=$(busctl --user call org.kde.KWin /Scripting org.kde.kwin.Scripting loadScript ss "$R/popups.js" island-popups) &&
        [[ $id =~ ^i\ ([0-9]+)$ ]] &&
        busctl --user call org.kde.KWin "/Scripting/Script${BASH_REMATCH[1]}" org.kde.kwin.Script run
}
stop_observing() {
    busctl --user call org.kde.KWin /Scripting org.kde.kwin.Scripting unloadScript s island-popups
}
no_popup() {
    [[ $(busctl --user call com.macosglass.IslandTrial /Driver com.macosglass.IslandTrial Quiet) == "b true" ]]
}
popup_seen() {
    [[ $(busctl --user call com.macosglass.IslandTrial /Driver com.macosglass.IslandTrial Popup) == "b true" ]]
}
dnd_off() { ui dnd-state | jq -e '.on == false and .inhibited == false' >/dev/null; }
quiet_now() { ui dnd-state | jq -e '.on and .inhibited' >/dev/null && no_popup; }

step_desktop_do_not_disturb() {
    open_ready || { fail not-ready; return 1; }
    ui_soon dnd on=1 || { fail no-do-not-disturb; return 1; }
    local ok=0
    if observe_popups && wait_for 10 quiet_now; then
        closed_answer q-dnd && ok=1
    else
        fail no-inhibition-or-observer
    fi
    if ! ui_quiet dnd on=0 || ! wait_for 10 dnd_off; then
        ok=0
        fail dnd-stuck
    elif ((ok)); then
        # The same observer must now see a real notification window.
        closed_answer q-control || ok=0
    fi
    stop_observing
    ((ok))
}

# "Mở" taken from the history, once the popup is long gone.
step_desktop_open_later() {
    local before
    before=$(notified)
    new_chat && send "q-later [slow=6]" && wait_for 30 begun q-later || { fail not-started; return 1; }
    close_tab || { fail not-closed; return 1; }
    wait_for 40 more_notified_than "$before" || { fail no-notification; return 1; }
    nap 30
    one_notification "$before" || { fail notification-words; return 1; }
    N=30
    ui_soon notify || { fail no-open-action; return 1; }
    wait_for 20 state_is '.expanded and .tab' || { fail not-opened; return 1; }
    answered q-later 30 || { fail answer-missing; return 1; }
}

restart_shell() { plasma restart && shell_back; }

step_desktop_shell_restart() {
    local before
    before=$(notified)
    new_chat && send "q-rs [slow=30]" && wait_for 30 begun q-rs || { fail not-started; return 1; }
    close_tab || { fail not-closed; return 1; }
    restart_shell || { fail no-panel-again; return 1; }
    wait_for 60 more_notified_than "$before" || { fail no-notification; return 1; }
    one_notification "$before" || { fail notification-words; return 1; }
    N=$(($(notified) - before))
    ui_soon notify || { fail no-open-action; return 1; }
    wait_for 20 state_is '.expanded and .tab' || { fail not-opened; return 1; }
    answered q-rs 30 || { fail answer-missing; return 1; }
}

secret() { "$TRIAL" secret "$1"; }
real_wallet() { [[ ${WALLET:-} == kwallet ]] || { fail no-real-wallet; return 1; }; }
wallet_locked() { [[ $(secret status) == locked ]]; }

# The run is over and the tab says KWallet is in the way, not that nobody is
# signed in.
wallet_over() {
    state_is '.trouble == "wallet" and (.phase == "ready" or .phase == "stopped") and (.starting | not)
        and .title == "KWallet đang khóa hoặc chưa chạy"
        and (.strip == "" or .strip == "KWallet đang khóa hoặc chưa chạy.")
        and (.words | test("Chưa đăng nhập") | not)'
}

# A locked wallet: what the tab says while it waits, Esc on the question, what it
# says 10 s later, and that "Thử lại" is enough once KWallet is open.
locked_wallet() { # step, tag
    new_chat || { ui_soon click name=aiHeaderNew; }
    open_tab || { fail not-opened; return 1; }
    wait_for 20 state_is '.phase == "ready"' || note "$1: before sending phase=$(state_of .phase) trouble=$(state_of .trouble)"
    send "$2" || { fail not-sent; return 1; }
    local asked=1 over=1 retried=1
    wait_for 30 state_is '.trouble == "wallet"' || asked=0
    note "$1: tab says trouble=$(state_of .trouble) title=$(state_of .title) strip=$(state_of .strip)"
    picture "$T/pictures/$1-asking.png"
    sudo "$TRIAL" key esc || note "$1: no key press"
    # The question took the focus, so the Island closed, and a tab that is not
    # shown asks nothing: the owner looks again.
    nap 1
    open_tab || note "$1: the Island did not open again"
    nap 8
    note "$1: 10 s after Esc phase=$(state_of .phase) trouble=$(state_of .trouble) title=$(state_of .title) words=$(state_of .words) strip=$(state_of .strip)"
    picture "$T/pictures/$1-refused.png"
    wallet_over || over=0
    secret unlock >/dev/null || { fail could-not-unlock; return 1; }
    ui_soon press "text=Thử lại" && wait_for 40 state_is '.phase == "ready" and .trouble == ""' || retried=0
    note "$1: after Thử lại phase=$(state_of .phase) trouble=$(state_of .trouble) title=$(state_of .title)"
    ((retried)) || stop_helper # so that the next question is asked from a clean start
    ask "${2}b" || { fail "no-answer-after:$(state_of .phase):$(state_of .trouble)"; return 1; }
    ((asked)) || { fail no-wallet-words; return 1; }
    ((over)) || { fail not-over-10s-after-esc; return 1; }
    ((retried)) || { fail retry-does-not-help; return 1; }
}

step_desktop_wallet_locked() {
    real_wallet || return 1
    open_ready || { fail not-ready; return 1; }
    stop_helper
    secret lock >/dev/null
    wallet_locked || { fail could-not-lock; return 1; }
    locked_wallet desktop.wallet-locked q-wl
}

step_desktop_wallet_stopped() {
    real_wallet || return 1
    close_tab
    stop_helper
    secret lock >/dev/null
    pkill -x ksecretd
    pkill -x kwalletd6
    nap 2
    [[ $(secret status) == absent ]] || note "desktop.wallet-stopped: the store answers again ($(secret status))"
    locked_wallet desktop.wallet-stopped q-ws
}

running() { pgrep -f -- "$1" >/dev/null; }
not_running() { ! running "$1"; }

step_desktop_sign_in() {
    secret clear || { fail could-not-sign-out; return 1; }
    stop_helper
    open_tab || { fail not-opened; return 1; }
    send q-si
    wait_for 45 state_is '.trouble == "sign-in"' || { fail "not-asked:$(state_of .phase):$(state_of .trouble)"; return 1; }
    nap 1
    ui_soon press "text=Đăng nhập" || ui_soon press "text=Đăng nhập với Google" || { fail no-button; return 1; }
    wait_for 30 running 'konsole .*login' || { fail no-window; return 1; }
    picture "$T/pictures/sign-in-window.png"
    wait_for 60 running firefox || { fail no-browser; return 1; }
    wait_for 60 not_running 'konsole .*login' || { fail window-stays; return 1; }
    nap 5
    N=$(pgrep -c -f firefox)
    local group
    group=$(cat "/proc/$(pgrep -o -f firefox)/cgroup" 2>/dev/null)
    note "desktop.sign-in: the browser's unit: ${group##*/}; a browser that is a plain child of agy: $(running island-browser-standin && echo lives || echo ended with the window)"
    ((N > 0)) || { fail browser-ended-with-the-window; return 1; }
    stop_helper
    nap 2
    running firefox || { fail browser-ended-with-the-helper; return 1; }
    [[ $group != *"$UNIT"* ]] || { fail browser-in-the-helpers-unit; return 1; }
    pkill -f firefox
    pkill -f island-browser-standin
    new_chat || { ui_soon click name=aiHeaderNew; }
    ask q-si2 || { fail "no-answer-signed-in:$(state_of .trouble)"; return 1; }
}

# Pictures of the answer, the model menu and the history, as things stand.
look() { # name
    open_ready || { fail "not-ready-$1"; return 1; }
    new_chat || { fail "no-new-chat-$1"; return 1; }
    send "q-$1 xem" && answered "q-$1" 45 || { fail "no-answer-$1"; return 1; }
    wait_for 5 state_is '.fits == true' || { fail window-clipped; return 1; }
    picture "$T/pictures/$1-answer.png" || { fail no-answer-picture; return 1; }
    ui_soon click name=aiModelChip && nap 1 && ui models | jq -e '.open' >/dev/null &&
        state_is '.fits' && picture "$T/pictures/$1-models.png" || { fail no-model-picture; return 1; }
    ui_soon click name=aiModelChip && ui_soon click name=aiHeaderHistory && nap 1 &&
        state_is '.history and .fits' && picture "$T/pictures/$1-history.png" || { fail no-history-picture; return 1; }
    ui_soon click name=aiHeaderBack
    close_tab
    [[ -s $T/pictures/$1-answer.png && -s $T/pictures/$1-models.png && -s $T/pictures/$1-history.png ]] || { fail "no-picture-$1"; return 1; }
    ship pictures
}

step_desktop_fusion() {
    kwriteconfig6 --file kdeglobals --group KDE --key widgetStyle Fusion
    systemctl --user set-environment QT_STYLE_OVERRIDE=Fusion QT_QUICK_CONTROLS_STYLE=Fusion
    local ok=0
    restart_shell && look fusion && ok=1
    N=$(tr '\0' '\n' <"/proc/$(pgrep -o -x plasmashell)/environ" 2>/dev/null | grep -Ec '^(QT_STYLE_OVERRIDE|QT_QUICK_CONTROLS_STYLE)=Fusion$')
    kwriteconfig6 --file kdeglobals --group KDE --key widgetStyle --delete
    systemctl --user unset-environment QT_STYLE_OVERRIDE QT_QUICK_CONTROLS_STYLE
    restart_shell || { fail no-panel-again; return 1; }
    ((N > 0)) || { fail no-fusion; return 1; }
    ((ok)) || return 1
}

scaled() { # scale
    local output
    output=$(state_of .screen)
    # The screen as plasmashell lays it out shrinks by the factor. Its devicePixelRatio
    # does not say: Qt gives whole numbers for a screen on Wayland, 2 for 1.5.
    local width
    if [[ $1 == 2 ]]; then
        kscreen-doctor "output.$output.mode.1920x1080@60" || { fail no-larger-mode; return 1; }
        wait_for 15 state_is '.width >= 1920 and .height >= 1080' || { fail mode-unchanged; return 1; }
    fi
    width=$(state_of .width)
    kscreen-doctor "output.$output.scale.$1" || { fail no-scale; return 1; }
    nap 4
    shell_back || { fail no-panel; return 1; }
    local ok=0
    N=$(state_of .width)
    state_is "(.width * $1 - $width | fabs) <= 2" && look "scale-$1" && ok=1
    kscreen-doctor "output.$output.scale.1"
    nap 3
    shell_back
    ((ok)) || { [[ $WHY != - ]] || fail scale-not-applied; return 1; }
}
step_desktop_scale_1_5() { scaled 1.5; }
step_desktop_scale_2() { scaled 2; }

resize_is() { ui resize-state | jq -e "$@" >/dev/null 2>&1; }

resize_set_style() { # expandStyle (0=morph, 1=classic), [reset_size=1]
    local style=$1 reset=${2:-0} count js
    js="let n = 0; const ps = panels(); for (let i = 0; i < ps.length; ++i) { const ws = ps[i].widgets('com.macosglass.island'); for (let j = 0; j < ws.length; ++j) { const w = ws[j]; w.currentConfigGroup = ['General']; w.writeConfig('expandStyle', $style);"
    if ((reset)); then
        js+=" w.writeConfig('expandedWidth', -1); w.writeConfig('expandedHeight', -1);"
    fi
    js+=" try { w.reloadConfig(); } catch (e) {} n += 1; } } print(n);"
    count=$(shell_script "$js" | tr -dc '0-9')
    [[ -n $count && $count -ge 1 ]]
}

resize_morph_at() { # tab, width, height, [need_ai]
    local tab=$1 w=$2 h=$3 need_ai=${4:-0} filter
    filter='.mode == "morph" and .expanded and .visible and .popupSettled and (.dragging | not)
        and .handlesActive and .fits and .activeTab == $tab and .resolvedTab == $tab
        and .bodyWidth == $w and .bodyHeight == $h
        and .windowWidth >= ($w + 32) and .windowHeight >= ($h + 32)
        and ($need_ai == 0 or .aiLoaded)'
    wait_for 20 resize_is --arg tab "$tab" --argjson w "$w" --argjson h "$h" --argjson need_ai "$need_ai" "$filter" || return 1
    nap 0.5
    resize_is --arg tab "$tab" --argjson w "$w" --argjson h "$h" --argjson need_ai "$need_ai" "$filter"
}

resize_classic_at() { # tab, width, height, [need_ai], [tol]
    local tab=$1 w=$2 h=$3 need_ai=${4:-0} tol=${5:-0} filter
    filter='.mode == "classic" and .expanded and .visible and .popupSettled
        and .activeTab == $tab and .resolvedTab == $tab
        and ((.bodyWidth - $w) | fabs) <= $tol and ((.bodyHeight - $h) | fabs) <= $tol
        and ((.fullWidth - .bodyWidth) | fabs) <= 1 and ((.fullHeight - .bodyHeight) | fabs) <= 1
        and .windowWidth >= .bodyWidth and .windowHeight >= .bodyHeight
        and ($need_ai == 0 or .aiLoaded)'
    wait_for 20 resize_is --arg tab "$tab" --argjson w "$w" --argjson h "$h" --argjson need_ai "$need_ai" --argjson tol "$tol" "$filter" || return 1
    nap 0.5
    resize_is --arg tab "$tab" --argjson w "$w" --argjson h "$h" --argjson need_ai "$need_ai" --argjson tol "$tol" "$filter"
}

resize_pill_reopen() { # fail_prefix
    close_tab && wait_for 10 resize_is '.expanded == false and .visible == false and .compactReady' ||
        { fail "$1-close"; return 1; }
    nap 0.5
    wait_for 10 resize_is '.expanded == false and .visible == false and .compactReady' ||
        { fail "$1-compact"; return 1; }
    ui_quiet pill-click || { fail "$1-click"; return 1; }
}

resize_flow() {
    local cw ch
    N=0
    ui_quiet close || true
    wait_for 10 resize_is '.mode == "morph" and (.expanded | not)' || { fail not-morph-default; return 1; }

    # Default Wayland Morph: start at natural Play size, resize to 500x600 and check every tab.
    ui_soon open tab=media || { fail no-open-media; return 1; }
    wait_for 20 resize_is '.mode == "morph" and .expanded and .visible and .popupSettled and .handlesActive
        and .activeTab == "media" and .resolvedTab == "media"
        and .bodyWidth > 0 and .bodyHeight > 0 and .bodyWidth < 500 and .bodyHeight < 600' ||
        { fail morph-natural-play; return 1; }
    ui_soon resize width=500 height=600 || { fail morph-resize-failed; return 1; }
    resize_morph_at media 500 600 || { fail morph-play-500x600; return 1; }
    resize_is '.savedWidth == 500 and .savedHeight == 600' || { fail morph-config-not-saved; return 1; }
    N=$((N + 1))
    picture "$T/pictures/resize-morph-play.png" || { fail no-morph-play-picture; return 1; }

    ui_soon tab tab=live && resize_morph_at live 500 600 || { fail morph-tab-live; return 1; }
    N=$((N + 1))
    ui_soon tab tab=timer && resize_morph_at timer 500 600 || { fail morph-tab-timer; return 1; }
    N=$((N + 1))
    resize_pill_reopen morph-pill-timer || return 1
    resize_morph_at timer 500 600 || { fail morph-pill-timer; return 1; }
    N=$((N + 1))
    ui_soon tab tab=privacy && resize_morph_at privacy 500 600 || { fail morph-tab-privacy; return 1; }
    N=$((N + 1))
    ui_soon tab tab=shelf && resize_morph_at shelf 500 600 || { fail morph-tab-shelf; return 1; }
    N=$((N + 1))
    ui_soon tab tab=ai && resize_morph_at ai 500 600 1 || { fail morph-tab-ai; return 1; }
    N=$((N + 1))
    picture "$T/pictures/resize-morph-ai.png" || { fail no-morph-ai-picture; return 1; }
    resize_pill_reopen morph-pill-ai || return 1
    resize_morph_at ai 500 600 1 || { fail morph-pill-ai; return 1; }
    N=$((N + 1))
    ui_soon tab tab=media && resize_morph_at media 500 600 || { fail morph-tab-play-back; return 1; }
    N=$((N + 1))

    # Close and reopen on a different tab, then restart plasmashell to verify real config persistence.
    close_tab && wait_for 10 resize_is '.expanded == false and .visible == false' || { fail morph-not-closed; return 1; }
    ui_soon open tab=timer && resize_morph_at timer 500 600 || { fail morph-reopen-timer; return 1; }
    N=$((N + 1))
    close_tab && wait_for 10 resize_is '.expanded == false and .visible == false' || { fail morph-not-closed-restart; return 1; }
    restart_shell || { fail morph-restart-shell; return 1; }
    ui_soon open tab=privacy && resize_morph_at privacy 500 600 || { fail morph-persist-privacy; return 1; }
    resize_is '.savedWidth == 500 and .savedHeight == 600' || { fail morph-persist-config; return 1; }
    N=$((N + 1))
    picture "$T/pictures/resize-morph-persisted.png" || { fail no-morph-persisted-picture; return 1; }
    close_tab && wait_for 10 resize_is '.expanded == false and .visible == false' || { fail morph-not-closed-classic; return 1; }

    # Classic Detached Blur Popup: switch via guest config, simulate native resize to 520x610, switch and reopen.
    resize_set_style 1 0 || { fail classic-set-style; return 1; }
    wait_for 15 resize_is '.mode == "classic" and (.expanded | not)' || { fail classic-mode-not-active; return 1; }
    ui_soon open tab=media || { fail classic-open-media; return 1; }
    wait_for 20 resize_is '.mode == "classic" and .expanded and .visible and .popupSettled
        and .activeTab == "media" and .resolvedTab == "media"
        and .upperWidth >= 520 and .upperHeight >= 610' || { fail classic-not-ready; return 1; }
    ui_soon resize width=520 height=610 || { fail classic-resize-failed; return 1; }
    resize_classic_at media 520 610 0 2 || { fail classic-play-520x610; return 1; }
    cw=$(ui resize-state | jq -r '.bodyWidth // 0') || { fail classic-read-size; return 1; }
    ch=$(ui resize-state | jq -r '.bodyHeight // 0') || { fail classic-read-size; return 1; }
    [[ $cw =~ ^[0-9]+$ && $ch =~ ^[0-9]+$ && ($cw != 500 || $ch != 600) ]] || { fail classic-not-distinct; return 1; }
    N=$((N + 1))

    ui_soon tab tab=live && resize_classic_at live "$cw" "$ch" || { fail classic-tab-live; return 1; }
    N=$((N + 1))
    ui_soon tab tab=ai && resize_classic_at ai "$cw" "$ch" 1 || { fail classic-tab-ai; return 1; }
    N=$((N + 1))
    picture "$T/pictures/resize-classic-ai.png" || { fail no-classic-ai-picture; return 1; }
    resize_pill_reopen classic-pill-ai || return 1
    resize_classic_at ai "$cw" "$ch" 1 || { fail classic-pill-ai; return 1; }
    N=$((N + 1))
    ui_soon tab tab=timer && resize_classic_at timer "$cw" "$ch" || { fail classic-tab-timer; return 1; }
    N=$((N + 1))
    resize_pill_reopen classic-pill-timer || return 1
    resize_classic_at timer "$cw" "$ch" || { fail classic-pill-timer; return 1; }
    N=$((N + 1))
    close_tab && wait_for 10 resize_is '.expanded == false and .visible == false' || { fail classic-not-closed; return 1; }
    ui_soon open tab=media && resize_classic_at media "$cw" "$ch" || { fail classic-reopen-media; return 1; }
    resize_is '.savedWidth == 500 and .savedHeight == 600' || { fail classic-clobbered-morph-config; return 1; }
    N=$((N + 1))
    picture "$T/pictures/resize-classic-reopen.png" && ship pictures || { fail no-classic-reopen-picture; return 1; }
}

step_desktop_resize() {
    local ok=0
    resize_flow && ok=1
    if ((!ok)); then
        note "desktop.resize failed (${WHY}): $(ui resize-state 2>/dev/null || echo unavailable)"
        picture "$T/pictures/resize-failed.png" && ship pictures
    fi
    ui_quiet close || true
    wait_for 10 resize_is '.expanded == false' || true
    if ! resize_set_style 0 1 || ! wait_for 15 resize_is '.mode == "morph" and (.expanded | not) and .savedWidth == -1 and .savedHeight == -1'; then
        if ((ok)); then
            fail mode-not-restored
            ok=0
        fi
    fi
    ((ok))
}
