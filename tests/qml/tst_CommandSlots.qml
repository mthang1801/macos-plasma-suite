import QtQuick
import QtTest
import "plasmoids/island/contents/ui/shared/CommandSlots.js" as CommandSlots

TestCase {
    name: "CommandSlots"

    function init() {
        compare(CommandSlots.trackedCount(), 0);
    }

    function test_steady_poll_reuses_one_name() {
        const names = new Set();
        for (let i = 0; i < 10000; ++i) {
            const name = CommandSlots.acquire("python3 probe.py", "priv");
            names.add(name);
            CommandSlots.release(name);
        }
        compare(names.size, 1);
        verify(names.has("python3 probe.py #priv=0"));
        compare(CommandSlots.trackedCount(), 0);
    }

    function test_concurrent_commands_get_distinct_names() {
        const a = CommandSlots.acquire("cmd", "req");
        const b = CommandSlots.acquire("cmd", "req");
        const c = CommandSlots.acquire("cmd", "req");
        compare(a, "cmd #req=0");
        compare(b, "cmd #req=1");
        compare(c, "cmd #req=2");
        compare(CommandSlots.trackedCount(), 3);

        CommandSlots.release(b);
        // Released middle slot 1 is the lowest slot not in use.
        const d = CommandSlots.acquire("cmd", "req");
        compare(d, "cmd #req=1");
        compare(CommandSlots.trackedCount(), 3);
        [a, c, d].forEach(CommandSlots.release);
    }

    function test_name_not_reused_before_release() {
        const first = CommandSlots.acquire("wpctl get-volume", "islandVol");
        compare(first, "wpctl get-volume #islandVol=0");

        const second = CommandSlots.acquire("wpctl get-volume", "islandVol");
        compare(second, "wpctl get-volume #islandVol=1");

        CommandSlots.release(first);
        const reused = CommandSlots.acquire("wpctl get-volume", "islandVol");
        compare(reused, "wpctl get-volume #islandVol=0");

        CommandSlots.release(second);
        CommandSlots.release(reused);
        compare(CommandSlots.trackedCount(), 0);
    }

    function test_bases_and_labels_independent() {
        const a = CommandSlots.acquire("cmdA", "audio");
        const b = CommandSlots.acquire("cmdB", "audio");
        const c = CommandSlots.acquire("cmdA", "probe");
        compare(a, "cmdA #audio=0");
        compare(b, "cmdB #audio=0");
        compare(c, "cmdA #probe=0");

        CommandSlots.release(a);
        const b2 = CommandSlots.acquire("cmdB", "audio");
        compare(b2, "cmdB #audio=1");
        const a2 = CommandSlots.acquire("cmdA", "audio");
        compare(a2, "cmdA #audio=0");
        [b, b2, c, a2].forEach(CommandSlots.release);
    }

    function test_tracked_state_stays_bounded() {
        for (let i = 0; i < 10000; ++i) {
            const name = CommandSlots.acquire("cmd-" + i, "req");
            CommandSlots.release(name);
        }
        compare(CommandSlots.trackedCount(), 0);
    }

    function test_every_importer_shares_the_names() {
        const other = Qt.createQmlObject(
            'import QtQuick\nimport "plasmoids/island/contents/ui/shared/CommandSlots.js" as CS\n'
                + 'QtObject { function acquire() { return CS.acquire("cmd", "shared"); } }\n',
            this,
            Qt.resolvedUrl("otherImporter.qml")
        );
        const mine = CommandSlots.acquire("cmd", "shared");
        const theirs = other.acquire();
        compare(mine, "cmd #shared=0");
        compare(theirs, "cmd #shared=1");
        CommandSlots.release(mine);
        CommandSlots.release(theirs);
        other.destroy();
    }

    function test_release_unknown_is_noop() {
        CommandSlots.release("never-acquired #x=0");
        compare(CommandSlots.trackedCount(), 0);

        const a = CommandSlots.acquire("cmd", "x");
        CommandSlots.release(a);
        CommandSlots.release(a);
        compare(CommandSlots.trackedCount(), 0);
        compare(CommandSlots.acquire("cmd", "x"), "cmd #x=0");
        CommandSlots.release("cmd #x=0");
    }

    // Up to 20 names held and dropped in random order: a plain object with add/delete
    // as the store segfaults Qt 6.10's JS engine under this pattern.
    function test_survives_heavy_overlapping_use() {
        const held = new Array(20).fill("");
        let live = 0;
        let peak = 0;
        for (let i = 0; i < 300000; ++i) {
            const j = Math.floor(Math.random() * held.length);
            if (Math.random() < 0.5) {
                if (held[j] === "") {
                    held[j] = CommandSlots.acquire("x" + j, "p");
                    live += 1;
                    peak = Math.max(peak, live);
                }
            } else if (held[j] !== "") {
                CommandSlots.release(held[j]);
                held[j] = "";
                live -= 1;
            }
            if (i % 1000 === 0 && CommandSlots.trackedCount() !== live) {
                fail("trackedCount mismatch at op " + i + ": got " + CommandSlots.trackedCount() + " expected " + live);
            }
        }
        verify(peak >= 16, "peak occupancy was only " + peak);
        for (let j = 0; j < held.length; ++j) {
            if (held[j] !== "") {
                compare(held[j], "x" + j + " #p=0");
                CommandSlots.release(held[j]);
            }
        }
        compare(CommandSlots.trackedCount(), 0);
    }
}
