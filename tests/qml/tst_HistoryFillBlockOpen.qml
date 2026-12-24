import QtQuick
import QtTest

// HistoryFillBlockCase with the panel open and scrolled.
HistoryFillBlockCase {
    name: "HistoryFillBlockOpen"

    function test_no_step_blocks_longer_than_8_ms_with_the_panel_open() {
        noStepBlocks(true);
    }
}
