import QtQuick
import QtTest
import "driver" as Trial

// For driver_test.sh: two drivers on one screen, as two panels there give.
Item {
    width: 100
    height: 100

    Trial.Driver {}
    Trial.Driver {}

    TestCase {
        name: "Two"
        when: windowShown
        function test_serve() {
            wait(15000)
        }
    }
}
