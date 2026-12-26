#!/usr/bin/env bash
# Feed desktop.queue the tab's replies and the stand-in's files independently.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d "${TMPDIR:-/var/tmp}/island-queue.XXXXXXXX") || exit 1
trap 'rm -r -- "$work"' EXIT
export HOME=$work CONSOLE=$work/lines TRIAL=trial
for part in lib steps-life steps-desktop; do
    # shellcheck source=/dev/null
    . "$here/$part.sh"
done
# Prefix mock state so bash dynamic scoping cannot collide with locals in queue_flow.
mock_dir=$STATE/cli/.gemini/island/conversations
mkdir -p "$T/pictures"

mock_msg_a='q-qa [quiet=6] [slow=22]'
mock_msg_b='q-qb chờ khi đóng'
mock_msg_c='q-qc [slow=30]'
mock_msg_d='q-qd [slow=16]'
mock_msg_e='q-qe hủy bỏ'

deliver_closed() {
    [[ $mock_fault != never_closed ]] || return 0
    mock_stage=b_done mock_a_done=1 mock_phase=ready mock_live_status=""
    [[ $mock_fault == b_not_answered ]] && mock_b_done=0 || mock_b_done=1
    [[ $mock_fault == stale_queue_reopen ]] || mock_queued=()
    [[ $mock_fault != reopen_early ]] || mock_expanded=true
    case $mock_fault in
        closed_twice) printf '%s\n' "$mock_msg_b" "$mock_msg_b" >>"$mock_dir/one.db" ;;
        closed_other) printf '%s\n' "$mock_msg_b" >>"$mock_dir/two.db" ;;
        *) printf '%s\n' "$mock_msg_b" >>"$mock_dir/one.db" ;;
    esac
}

finish_d() {
    mock_d_done=1 mock_d_live=0 mock_phase=ready mock_live_status="" mock_stage=d_done
    case $mock_fault in
        cancelled_delivered) printf '%s\n' "$mock_msg_e" >>"$mock_dir/one.db" ;;
        cancelled_other_db) printf '%s\n' "$mock_msg_e" >>"$mock_dir/two.db" ;;
    esac
}

wait_for() {
    shift
    for _ in 1 2 3; do
        "$@" && return 0
        if [[ $1 == closed_delivered && $mock_stage == a_closed && $mock_expanded == false ]]; then
            deliver_closed
        elif [[ $1 == answer_in && ${2:-} == q-qd && $mock_stage == d_running ]]; then
            finish_d
        fi
    done
    return 1
}
nap() { :; }
evidence() { :; }
ship() { :; }
picture() { mkdir -p "$(dirname "$1")"; echo picture >"$1"; }

queue_json() {
    local items='[]' i status send send_on
    for ((i = 0; i < ${#mock_queued[@]}; i++)); do
        status='Đang chờ gửi'
        send=""
        send_on=false
        if [[ $mock_held == true ]]; then
            status='Chưa gửi'
            if ((i == 0)) || [[ $mock_fault == second_has_send ]]; then
                send='Gửi'
                send_on=true
            fi
        elif [[ $mock_fault == wrong_waiting_status && ${mock_queued[i]} == "$mock_msg_b" ]]; then
            status='Chưa gửi'
        fi
        items=$(jq -c --arg text "${mock_queued[i]}" --arg status "$status" --arg send "$send" --argjson on "$send_on" \
            '. + [{text:$text,status:$status,send:$send,sendEnabled:$on,cancel:"Hủy",cancelEnabled:true}]' <<<"$items")
    done
    jq -cn --argjson held "$mock_held" --argjson items "$items" '{held:$held,items:$items}'
}

ui() {
    case $1 in
        state)
            local stop_btn=false stop_beside=false
            if [[ $mock_phase == streaming ]]; then
                if [[ -n $mock_box ]]; then
                    stop_beside=true
                else
                    stop_btn=true
                fi
            fi
            jq -cn --arg phase "$mock_phase" --argjson open "$mock_expanded" --arg chat "$mock_chat" \
                --arg text "$mock_box" --arg live "$mock_live_status" \
                --argjson stopBtn "$stop_btn" --argjson stopBeside "$stop_beside" \
                '{phase:$phase,expanded:$open,shown:$open,tab:true,chat:$chat,text:$text,pending:false,liveStatus:$live,stopButton:$stopBtn,stopBeside:$stopBeside}' ;;
        open)
            mock_expanded=true
            [[ $mock_fault != wrong_chat_reopen || $mock_stage != b_done ]] || mock_chat="other-chat" ;;
        close)
            mock_expanded=false
            [[ $mock_stage != a_waiting ]] || mock_stage=a_closed ;;
        type)
            local next=${2#text=}
            if [[ $mock_fault == draft_not_cleared && $mock_stage == d_done && -z $next ]]; then
                return 0
            fi
            mock_box=$next ;;
        queue)
            queue_json ;;
        queue-send)
            local target=${2#text=}
            [[ $mock_held == true && ${#mock_queued[@]} -gt 0 && ${mock_queued[0]} == "$target" ]] || return 1
            mock_queued=("${mock_queued[@]:1}")
            mock_held=false
            if [[ $mock_fault == head_sent_twice ]]; then
                printf '%s\n' "$mock_msg_d" "$mock_msg_d" >>"$mock_dir/one.db"
            else
                printf '%s\n' "$mock_msg_d" >>"$mock_dir/one.db"
            fi
            if [[ $mock_fault == head_ended_early ]]; then
                mock_d_done=1 mock_d_live=0 mock_phase=ready mock_live_status="" mock_stage=d_done
            else
                mock_d_done=0 mock_d_live=1 mock_phase=streaming mock_live_status='Đang trả lời…' mock_stage=d_running
            fi ;;
        queue-cancel)
            local target=${2:-} idx=-1 i
            local rest=()
            if [[ -n $target ]]; then
                target=${target#text=}
            elif ((${#mock_queued[@]} > 0)); then
                target=${mock_queued[0]}
            fi
            for ((i = 0; i < ${#mock_queued[@]}; i++)); do
                if ((idx < 0)) && [[ ${mock_queued[i]} == "$target" ]]; then
                    idx=$i
                else
                    rest+=("${mock_queued[i]}")
                fi
            done
            ((idx >= 0)) || return 1
            if [[ $mock_fault == cancel_no_clear && $target == "$mock_msg_e" ]]; then
                return 0
            fi
            mock_queued=("${rest[@]}")
            if ((${#mock_queued[@]} == 0)); then mock_held=false; fi
            if [[ $mock_fault == wrong_restore_order && -n $mock_box ]]; then
                mock_box="${mock_box}"$'\n\n'"${target}"
            elif [[ $mock_fault == lost_draft || -z $mock_box ]]; then
                mock_box=$target
            else
                mock_box="${target}"$'\n\n'"${mock_box}"
            fi ;;
        click)
            case $2 in
                name=aiHeaderNew)
                    mock_chat="" mock_phase=ready mock_live_status="" mock_queued=() mock_held=false ;;
                name=aiSend)
                    if [[ $mock_phase == ready && $mock_box == "$mock_msg_a" ]]; then
                        mkdir -p "$mock_dir"
                        mock_chat="chat-q"
                        printf '%s\n' "$mock_box" >>"$mock_dir/one.db"
                        mock_box=""
                        mock_phase=streaming
                        mock_stage=a_thinking
                        [[ $mock_fault == no_thinking ]] && mock_live_status='Đang trả lời…' || mock_live_status='Đang suy luận…'
                    elif [[ $mock_phase == streaming && $mock_box == "$mock_msg_b" ]]; then
                        mock_queued+=("$mock_box")
                        [[ $mock_fault == composer_not_cleared ]] || mock_box=""
                        mock_live_status='Đang trả lời…'
                        mock_stage=a_waiting
                        [[ $mock_fault != sent_before_close ]] || printf '%s\n' "$mock_msg_b" >>"$mock_dir/one.db"
                    elif [[ $mock_phase == ready && $mock_box == "$mock_msg_c" ]]; then
                        printf '%s\n' "$mock_box" >>"$mock_dir/one.db"
                        mock_box=""
                        mock_phase=streaming
                        mock_live_status='Đang trả lời…'
                        mock_stage=c_running
                    elif [[ $mock_phase == streaming && ($mock_box == "$mock_msg_d" || $mock_box == "$mock_msg_e") ]]; then
                        mock_queued+=("$mock_box")
                        mock_box=""
                    elif [[ $mock_phase == streaming && -z $mock_box ]]; then
                        mock_phase=ready mock_live_status=""
                    else
                        return 1
                    fi ;;
                name=aiStopBeside)
                    [[ $mock_phase == streaming && -n $mock_box ]] || return 1
                    mock_phase=ready mock_live_status="" mock_stage=c_stopped
                    if [[ $mock_fault == c_finished_not_stopped ]]; then
                        mock_c_stopped=0 mock_c_done=1
                    else
                        mock_c_stopped=1 mock_c_done=0
                    fi
                    [[ $mock_fault == not_held ]] && mock_held=false || mock_held=true
                    [[ $mock_fault != delivered_while_held ]] || printf '%s\n' "$mock_msg_d" >>"$mock_dir/one.db" ;;
                *) return 1 ;;
            esac ;;
        answer)
            case ${2#tag=} in
                q-qa)
                    if ((mock_a_done)); then
                        echo '{"stopped":false,"heads":1,"ends":1,"turn":1,"ordered":true,"live":0}'
                    elif [[ $mock_stage == a_thinking ]]; then
                        echo '{"stopped":false,"heads":0,"ends":0,"turn":1,"ordered":false,"live":0}'
                    else
                        echo '{"stopped":false,"heads":0,"ends":0,"turn":1,"ordered":false,"live":1}'
                    fi ;;
                q-qb)
                    if ((mock_b_done)); then
                        echo '{"stopped":false,"heads":1,"ends":1,"turn":2,"ordered":true,"live":0}'
                    else
                        echo '{"stopped":false,"heads":0,"ends":0,"turn":0,"ordered":false,"live":0}'
                    fi ;;
                q-qc)
                    if ((mock_c_stopped)); then
                        echo '{"stopped":true,"heads":1,"ends":0,"turn":3,"ordered":false,"live":0}'
                    elif ((mock_c_done)); then
                        echo '{"stopped":false,"heads":1,"ends":1,"turn":3,"ordered":true,"live":0}'
                    else
                        echo '{"stopped":false,"heads":0,"ends":0,"turn":3,"ordered":false,"live":1}'
                    fi ;;
                q-qd)
                    if ((mock_d_done)); then
                        echo '{"stopped":false,"heads":1,"ends":1,"turn":4,"ordered":true,"live":0}'
                    elif ((mock_d_live)); then
                        echo '{"stopped":false,"heads":0,"ends":0,"turn":4,"ordered":false,"live":1}'
                    else
                        echo '{"stopped":false,"heads":0,"ends":0,"turn":0,"ordered":false,"live":0}'
                    fi ;;
                *) return 1 ;;
            esac ;;
        *) return 1 ;;
    esac
}

failed=0
check() {
    mock_fault=$1
    mock_chat="" mock_phase=ready mock_expanded=true mock_box="" mock_live_status="" mock_stage=init
    mock_queued=() mock_held=false
    mock_a_done=0 mock_b_done=0 mock_c_stopped=0 mock_c_done=0 mock_d_done=0 mock_d_live=0
    rm -rf -- "$mock_dir" "$T/pictures"
    mkdir -p "$T/pictures"
    if [[ $mock_fault != independent_empty_db ]]; then
        mkdir -p "$mock_dir"
        printf 'earlier\n' >"$mock_dir/two.db"
    fi
    : >"$CONSOLE"
    run_step desktop queue
    local want="FAIL n=[^ ]+ why=$2"
    case $mock_fault in
        good|independent_empty_db) want='PASS n=4 why=-' ;;
        closed_twice) want='FAIL n=3 why=wrong-closed-prompts' ;;
        delivered_while_held) want='FAIL n=4 why=delivered-while-held' ;;
        head_sent_twice) want='FAIL n=5 why=wrong-head-prompts' ;;
        cancelled_delivered|cancelled_other_db) want='FAIL n=5 why=wrong-prompts' ;;
    esac
    grep -Eq "^ISLAND_STEP desktop\.queue $want$" "$CONSOLE" ||
        { echo "queue_step_test: $mock_fault: $(cat "$CONSOLE"), expected $want"; failed=1; }
}

check good -
[[ -s $T/pictures/queue-thinking.png && -s $T/pictures/queue-waiting.png && -s $T/pictures/queue-held.png ]] ||
    { echo "queue_step_test: missing pictures"; failed=1; }
[[ -z $mock_box && ${#mock_queued[@]} == 0 && $mock_phase == ready ]] ||
    { echo "queue_step_test: dirty state left behind (box=$mock_box queued=${#mock_queued[@]} phase=$mock_phase)"; failed=1; }

check independent_empty_db -
check no_thinking no-thinking
check composer_not_cleared queue-not-cleared
check wrong_waiting_status not-waiting
check sent_before_close sent-before-close
check never_closed not-sent-while-closed
check closed_twice wrong-closed-prompts
check closed_other wrong-closed-prompts
check reopen_early reopened-early
check wrong_chat_reopen wrong-chat
check stale_queue_reopen stale-queue
check b_not_answered b-not-answered
check c_finished_not_stopped not-stopped-answer
check not_held not-held
check second_has_send not-held
check delivered_while_held delivered-while-held
check head_sent_twice wrong-head-prompts
check head_ended_early head-ended-early
check cancel_no_clear cancel-not-cleared
check wrong_restore_order draft-not-restored
check lost_draft draft-not-restored
check cancelled_delivered wrong-prompts
check cancelled_other_db wrong-prompts
check draft_not_cleared draft-not-cleared

((failed)) || echo "queue_step_test: ok"
exit "$failed"
