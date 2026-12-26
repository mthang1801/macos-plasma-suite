#!/usr/bin/env bash
# Feed the step the tab's replies and the stand-in's files independently.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d "${TMPDIR:-/var/tmp}/island-edit.XXXXXXXX") || exit 1
trap 'rm -r -- "$work"' EXIT
export HOME=$work CONSOLE=$work/lines TRIAL=trial
for part in lib steps-life steps-desktop; do
    # shellcheck source=/dev/null
    . "$here/$part.sh"
done
dir=$STATE/cli/.gemini/island/conversations
mkdir -p "$dir" "$T/pictures"
wait_for() { shift; "$@"; }
nap() { :; }
evidence() { :; }
ship() { :; }
picture() { echo picture >"$1"; }
helper_pid() { echo "$pid"; }
stop_helper() { pid=0; }
new_chat() { ((pid)) || pid=20; }

ui() {
    case $1 in
        state)
            jq -n --arg text "$box" --arg strip "$strip" --argjson open "$expanded" \
                '{phase:"ready",expanded:$open,shown:true,tab:true,chat:"chat",text:$text,editStrip:$strip}' ;;
        type) box=${2#text=} ;;
        answer)
            local n=1
            [[ $2 != tag=q-fix ]] || n=2
            echo "{\"heads\":1,\"ends\":1,\"turn\":$n,\"ordered\":true,\"live\":0}" ;;
        hover) hovered=$2 ;;
        click)
            case $2 in
                name=aiSend) echo "$box" >>"$dir/one.db"; box= ;;
                name=editMessage)
                    [[ $hovered == "text=q-edit thứ hai" ]] || return 1
                    hovered="" aside=$box box="q-edit thứ hai" strip="Đang sửa tin đã gửi"
                    [[ $fault != strip ]] || strip=
                    [[ $fault != text ]] || box=sai ;;
            esac ;;
        marks)
            local old='["Đã sửa"]' new='[]'
            if [[ $sent == 0 ]]; then
                [[ $fault == premature ]] || old='[]'
                echo "{\"users\":[{\"text\":\"q-edit thứ hai\",\"marks\":$old}]}"
                return
            fi
            case $fault in
                missing) old='[]' ;;
                both) new=$old ;;
                restart) [[ $pid != 20 ]] || old='[]' ;;
            esac
            echo "{\"users\":[{\"text\":\"q-edit thứ hai\",\"marks\":$old},{\"text\":\"q-fix thứ ba\",\"marks\":$new}]}" ;;
        row|close) : ;;
        *) return 1 ;;
    esac
}
close_tab() { :; }
sudo() {
    case $* in
        'trial key enter')
            sent=1
            case $fault in
                twice) printf '%s\n' "$box" "$box" >>"$dir/one.db" ;;
                other) printf 'khác\n%s\n' "$box" >"$dir/two.db" ;;
                changed) echo "$box thêm" >>"$dir/one.db" ;;
                *) echo "$box" >>"$dir/one.db" ;;
            esac
            box=$aside strip=
            [[ $fault != lost ]] || box= ;;
        'trial key esc')
            box=$aside strip=
            case $fault in
                escaped) echo 'gửi nhầm' >>"$dir/two.db" ;;
                closed) expanded=false ;;
                cancel) box= ;;
            esac ;;
        *) return 1 ;;
    esac
}

failed=0
check() {
    fault=$1 box="" strip="" hovered="" expanded=true pid=10 sent=0
    printf 'earlier\n' >"$dir/two.db"
    : >"$dir/one.db"
    : >"$CONSOLE"
    run_step desktop edit
    local want="FAIL n=[^ ]+ why=$2"
    [[ $fault != twice ]] || want="FAIL n=2 why=wrong-prompts"
    [[ $fault != good ]] || want='PASS n=1 why=-'
    grep -Eq "^ISLAND_STEP desktop.edit $want$" "$CONSOLE" ||
        { echo "edit_step_test: $fault: $(cat "$CONSOLE"), expected $want"; failed=1; }
}
check good -
[[ -s $T/pictures/edit-strip.png && -s $T/pictures/edit-mark.png ]] || { echo "missing pictures"; failed=1; }
check premature premature-mark
check missing wrong-mark
check both wrong-mark
check restart mark-not-restored
check twice wrong-prompts
check changed wrong-prompts
check other wrong-prompts
check lost draft-not-restored
check strip edit-not-open
check text edit-not-open
check cancel escape-failed
check closed escape-failed
check escaped sent-on-escape
((failed)) || echo "edit_step_test: ok"
exit "$failed"
