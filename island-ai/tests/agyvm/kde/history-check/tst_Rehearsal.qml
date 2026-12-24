import QtQuick
import QtTest

// The tab alone, for rehearse.sh. The broker ends this process when it has seen
// enough; the driver inside the tab does the work.
Item {
    width: 620
    height: 520

    Loader {
        width: 550
        source: "TrialChat.qml"
    }

    TestCase {
        name: "Rehearsal"
        when: windowShown
        function test_run() { wait(180000) }
    }
}
