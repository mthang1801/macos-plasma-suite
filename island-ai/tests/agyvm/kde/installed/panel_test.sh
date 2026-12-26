#!/usr/bin/env bash
# The two-screen step takes its second panel away again, however it ends: left
# there, two Islands take turns at what the later steps ask.
# panel_test.sh [STEPS-DESKTOP.SH]
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=steps-desktop.sh
. "${1:-$here/steps-desktop.sh}"
work=$(mktemp -d "${TMPDIR:-/var/tmp}/island-panel.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
T=$work

shell_script() {
    case $1 in
    'print(screenCount)') echo 2 ;;
    *addWidget*) echo 42 ;;
    *) printf '%s\n' "$1" >>"$work/scripts" ;;
    esac
}
wait_for() { shift; "$@"; }
island_count_is() { [[ $1 == 1 ]]; } # the second Island never answers
fail() { WHY=$1; return 1; }
ui() { :; }
picture() { :; }
nap() { :; }

failed=0
bad() { echo "panel_test: $*"; failed=1; }
step_desktop_two_screens && bad "it passes without a second Island"
[[ ${WHY:-} == second-island-missing ]] || bad "why=${WHY:-}"
grep -q 'p.id === 42.*remove()' "$work/scripts" 2>/dev/null || bad "the second panel stays"

((failed)) || echo "panel_test: ok"
exit "$failed"
