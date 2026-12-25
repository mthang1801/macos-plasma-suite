#!/usr/bin/env bash
# A prep-cycles --history run with no VM, in a namespace with its own session bus
# and no network: the driver as prep-cycles puts it into main.qml, the real tab,
# the guest broker started once per cycle and cycles-verdict on the lines that
# came out. Not plasmashell, so the memory figures in that log are made up.
# ISLAND_QMLTESTRUNNER names a qmltestrunner binary (Qt 6). CYCLES, default 3.
set -euo pipefail
umask 077
runner=$(realpath -e "${ISLAND_QMLTESTRUNNER:?set it to a qmltestrunner binary}")
here=$(cd "$(dirname "$0")" && pwd)
cycles="${CYCLES:-3}"
stage=$(mktemp -d "${TMPDIR:-/var/tmp}/history-cycles.XXXXXXXX")
trap 'rm -r -- "$stage"' EXIT

CYCLES=$cycles "$here/prep-cycles" --work "$stage/w" --history morph >/dev/null
ui="$stage/w/overlay/fixture/plasmoids/island/contents/ui"
cp -r "$ui" "$stage/tab"
cp "$stage/w/overlay/fixture/broker" "$stage/broker"
cp -- "$runner" "$stage/runner"

# The cycle probe as it stands in the prepared main.qml, from the line after
# activeTab to the end of its driver timer.
driver=$(awk '
    on { print; if (timer && $0 == "    }") exit; if (/id: qaCycleDriver/) timer = 1 }
    /property string activeTab:/ { on = 1 }
' "$stage/tab/main.qml")
[[ $driver == *'id: qaCycleDriver'* ]]
{
    cat <<'END'
import QtQuick
import QtTest

Item {
    id: root
    width: 620
    height: 520

    property string activeTab: "timer"
    readonly property bool useMonolithicMorph: true
    property var popupCardRef: null
    function openTab(tab) { holder.visible = true; activeTab = tab }
END
    printf '%s\n' "$driver"
    cat <<'END'

    Item {
        id: morphOverlay
        anchors.fill: parent
        readonly property alias contentItem: holder
        readonly property bool popupSettled: true
        property var aiResizeModel: null
        signal afterAnimating()
        function collapse() { holder.visible = false }
        Item {
            id: holder
            anchors.fill: parent
            Loader {
                objectName: "aiTrialLoader"
                width: 550
                active: root.activeTab === "ai"
                source: "TrialChat.qml"
            }
        }
    }

    TestCase {
        name: "Cycles"
        when: windowShown
        function test_run() { wait(600000) }
    }
}
END
} >"$stage/tab/tst_Cycles.qml"

echo "test:x:$(id -u):$(id -g):Test:/tmp/home:/bin/bash" >"$stage/passwd"
echo "test:x:$(id -g):" >"$stage/group"
limit=$((60 + cycles * 30))
rc=0
timeout "$limit" bwrap --unshare-all --die-with-parent --new-session --clearenv --cap-drop ALL \
    --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/lib /lib --symlink usr/lib64 /lib64 \
    --ro-bind /etc/fonts /etc/fonts --ro-bind /etc/ld.so.cache /etc/ld.so.cache \
    --ro-bind "$stage/passwd" /etc/passwd --ro-bind "$stage/group" /etc/group \
    --proc /proc --dev /dev --tmpfs /tmp --dir /tmp/home --dir /run --ro-bind "$stage" /stage --chdir /tmp \
    --setenv PATH /usr/bin --setenv LANG C.UTF-8 --setenv HOME /tmp/home --setenv XDG_RUNTIME_DIR /tmp/home \
    --setenv QT_QPA_PLATFORM offscreen --setenv QT_QUICK_BACKEND software \
    --setenv QT_QUICK_CONTROLS_STYLE "${STYLE:-Basic}" --setenv QT_FORCE_STDERR_LOGGING 1 \
    --setenv CYCLES "$cycles" --setenv ISLAND_REHEARSE_TAB /stage/tab --setenv ISLAND_QMLTESTRUNNER /stage/runner \
    --setenv ISLAND_QA_BUS 1 \
    -- /usr/bin/dbus-run-session -- /stage/broker -test.run '^TestGuestHistoryCycles$' -test.v \
    >"$stage/out" 2>&1 || rc=$?
grep -aE 'QA_HISTORY|Error|guest_panel_test|^(--- )?(PASS|FAIL|ok)' "$stage/out" || :
if ((rc)); then
    tail -20 "$stage/out" >&2
    echo "history_test: the run failed ($rc)" >&2
    exit 1
fi

failures=0
for ((c = 1; c <= cycles; c++)); do
    grep -aqE "QA_HISTORY $c rows=200 blocks=[1-9][0-9]* menu=1 left=0\$" "$stage/out" || {
        echo "FAIL cycle $c: $(grep -a "QA_HISTORY $c " "$stage/out" || echo 'no QA_HISTORY line')" >&2
        failures=$((failures + 1))
    }
done
((failures == 0)) || { echo "history_test: $failures cycle(s) failed" >&2; exit 1; }

# The verdict reads the lines of the tab as they came, beside made-up memory.
{
    echo HISTORY_MODE
    echo 'PSS_BASE 300000'
    echo 'SMAPS 0 base Pss=300000 PrivDirty=250000'
    for ((c = 1; c <= cycles; c++)); do
        grep -a "QA_HISTORY $c " "$stage/out"
        grep -a "QA_PANEL pollers [0-9]* cycle $c " "$stage/out"
        for s in closed released; do
            echo "PSS_CYCLE $c $s 300000"
            echo "SMAPS $c $s Pss=300000 PrivDirty=250000"
        done
        echo "SESSION $c locked=no dpms=On"
    done
} >"$stage/status"
if ((cycles >= 3)); then
    CYCLES=$cycles "$here/cycles-verdict" "$stage/status" >"$stage/verdict" || { cat "$stage/verdict" >&2; exit 1; }
    grep -E '^(max_pollers|verdict=)' "$stage/verdict"
fi
echo "history_test: $cycles cycles listed 200 conversations, opened the row menu and a conversation each"
