import QtQuick
import QtTest

// HistoryFillBlockCase with the panel closed.
HistoryFillBlockCase {
    name: "HistoryFillBlock"

    function test_no_step_blocks_longer_than_8_ms_with_the_panel_closed() {
        noStepBlocks(false);
    }
}
