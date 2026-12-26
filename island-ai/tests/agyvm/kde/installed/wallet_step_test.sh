#!/usr/bin/env bash
# What the wallet steps demand of the tab, with the tab's state given.
# wallet_step_test.sh [STEPS-DESKTOP.SH]
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=steps-desktop.sh
. "${1:-$here/steps-desktop.sh}"
work=$(mktemp -d "${TMPDIR:-/var/tmp}/island-wallet-step.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
T=$work TRIAL=trial

tab() { # phase trouble title words
    printf '{"phase":"%s","trouble":"%s","title":"%s","words":"%s","strip":"","starting":false}' "$@"
}
asking=$(tab connecting wallet "Đang chờ mở khóa KWallet" "Nhập mật khẩu KWallet ở cửa sổ vừa hiện.")
locked=$(tab ready wallet "KWallet đang khóa hoặc chưa chạy" "Mở khóa rồi thử lại.")
stopped=$(tab ready wallet "KWallet đang khóa hoặc chưa chạy" "Mở KWallet rồi thử lại.")
signin=$(tab ready wallet "Chưa đăng nhập agy" "Đăng nhập một lần, KWallet.")
fine=$(tab ready "" "" "")

state_is() { jq -e "$1" <<<"$now" >/dev/null 2>&1; }
state_of() { jq -r "$1" <<<"$now"; }
sudo() { now=$once_esc; }                  # the Esc
ui_soon() { [[ $2 != "text=Thử lại" ]] || { pressed=1 && now=$once_retried; }; }
wait_for() { shift; "$@"; }
new_chat() { :; }
open_tab() { :; }
send() { :; }
ask() { :; }
secret() { :; }
stop_helper() { :; }
note() { :; }
picture() { :; }
nap() { :; }
fail() { WHY=$1; return 1; }

failed=0
run() { # name, expected why or "-", state after Esc, state after "Thử lại"
    now=$asking once_esc=$3 once_retried=$4 pressed=0 WHY=-
    local code=0
    locked_wallet "$1" q-t || code=1
    [[ $WHY == "$2" && $code == $([[ $2 == - ]] && echo 0 || echo 1) ]] ||
        { echo "wallet_step_test: $1: exit $code why=$WHY, expected why=$2"; failed=1; }
}
run "locked, then retried" - "$locked" "$fine"
run "stopped, then retried" - "$stopped" "$fine"
run "waits for ever" not-over-10s-after-esc "$asking" "$fine"
run "extra words" not-over-10s-after-esc "$(tab ready wallet "KWallet đang khóa hoặc chưa chạy xyz" "")" "$fine"
run "old words" not-over-10s-after-esc "$(tab ready wallet "KWallet đang khóa" "Mở khóa rồi thử lại.")" "$fine"
run "says sign-in" not-over-10s-after-esc "$signin" "$fine"
run "retry does nothing" retry-does-not-help "$locked" "$locked"
((pressed)) || { echo "wallet_step_test: Thử lại is never pressed"; failed=1; }

((failed)) || echo "wallet_step_test: ok"
exit "$failed"
