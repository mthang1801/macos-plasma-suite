#!/usr/bin/env bash
# Cross-script contracts that cannot be exercised by a single guest step.
set -uo pipefail
cd "$(dirname "$0")" || exit 1
failed=0
need() { grep -Eq -- "$2" "$1" || { echo "FAIL $1 lacks $2"; failed=1; }; }
for pair in desktop:edit desktop:queue life:reopen life:stop life:attachments life:model life:disconnect life:three-deaths life:limits life:emergency \
    setup:uninstall setup:delete-history setup:new-login slow:send-at-release; do
    need steps.list "^${pair%:*} [12] ${pair#*:}$"
done
need steps.list '^setup 1 toggle$'
if grep -q 'numbers 1 released' steps.list; then echo 'FAIL fake release'; failed=1; fi
need run.sh 'all\).*slow'
need run.sh 'limit=.*1[2-9]00'
need run.sh 'fixture_hash'
need run.sh 'rmdir -- .*results'
need verdict.sh 'ISLAND_PRODUCT'
need lib.sh 'step != qml-errors'
need selftest.sh 'PASS .*bad '
need not-tried.txt first-answer
need rehearse.sh 'trap .*TERM'
need driver_test.sh 'ISLAND_TRIAL_SANDBOX'
need steps-life.sh 'q-kill.*history|history.*q-kill'
need steps-life.sh 'fail .*old-version|fail .*run-changed'
need steps-desktop.sh 'KWallet đang khóa hoặc chưa chạy'
need steps-desktop.sh 'N > 0.*fail .*fusion'
need steps-desktop.sh 'mode\.'
need steps-desktop.sh '^step_desktop_queue\(\)'
need steps-desktop.sh 'closed_delivered.*not-sent-while-closed'
need steps-desktop.sh 'Chưa gửi.*Gửi.*Hủy'
need steps-desktop.sh 'queue-held\.png.*ship pictures'
need driver/contents/ui/Driver.qml 'objectName === "queuedMessage"'
need steps-setup.sh 'ship .*after-power-cut.png'
need session.sh 'open_wallet .*return 1'
if grep -E 'WALLET=fake|N=\$\(prompters\)' session.sh steps-desktop.sh; then failed=1; fi
for f in ./*.sh; do
    if grep -q 'mktemp -d [/]var/tmp/' "$f"; then echo "FAIL ignores TMPDIR $f"; failed=1; fi
done
((failed)) || echo "contracts: ok"
exit "$failed"
