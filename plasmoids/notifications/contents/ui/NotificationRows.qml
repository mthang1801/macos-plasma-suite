import QtQuick

// The list the Notification Center shows. It reads its source at most once per interval and applies
// only the differences, so a card lives as long as its message does.
Item {
    id: root

    visible: false

    property bool active: false
    property int interval: 100
    // Returns the entries, newest state, in display order, each with its own key.
    property var read: function() { return []; }
    readonly property alias rows: model

    signal beforeSync()
    signal afterSync()

    // What the model holds, as plain objects: comparing with these is cheaper than model.get().
    property var shown: []
    property bool completed: false

    // A ListModel fixes its roles and their types at the first insert.
    readonly property var emptyEntry: ({
        notificationId: 0, isGroup: false, isInGroup: false, groupExpanded: false, groupCount: 0,
        appName: "", summary: "", body: "", iconName: "", timeMs: 0, createdMs: 0, critical: false,
        closable: false, hasDefaultAction: false, actionsJson: "", desktopEntry: ""
    })

    ListModel {
        id: model
    }

    Timer {
        id: pause
        interval: root.interval
        onTriggered: root.sync()
    }

    // The source changed. A running wait is not restarted, so a steady stream still gets through.
    function schedule() {
        if (active && !pause.running) {
            pause.start();
        }
    }

    function indexOf(key) {
        return shown.findIndex(function(entry) { return entry.key === key; });
    }

    function completeEntry(entry) {
        const row = { key: String(entry.key) };
        for (const name in emptyEntry) {
            const value = entry[name];
            // value !== value is true for NaN.
            row[name] = value === undefined || value === null || value !== value ? emptyEntry[name] : value;
        }
        return row;
    }

    function sync() {
        if (!active) {
            return;
        }
        const next = read().map(completeEntry);
        const keys = new Set(next.map(function(row) { return row.key; }));
        let changed = false;
        const change = function() {
            if (!changed) {
                changed = true;
                root.beforeSync();
            }
        };

        for (let i = shown.length - 1; i >= 0; --i) {
            if (!keys.has(shown[i].key)) {
                change();
                shown.splice(i, 1);
                model.remove(i);
            }
        }
        for (let i = 0; i < next.length; ++i) {
            const row = next[i];
            const from = i < shown.length && shown[i].key === row.key ? i : indexOf(row.key);
            if (from < 0) {
                change();
                shown.splice(i, 0, row);
                model.insert(i, Object.assign({ detailsExpanded: false }, row));
                continue;
            }
            if (from !== i) {
                change();
                shown.splice(i, 0, shown.splice(from, 1)[0]);
                model.move(from, i, 1);
            }
            const old = shown[i];
            shown[i] = row;
            for (const name in row) {
                if (row[name] !== old[name]) {
                    change();
                    model.setProperty(i, name, row[name]);
                }
            }
        }

        if (changed) {
            afterSync();
        }
    }

    function setDetails(key, on) {
        const i = indexOf(key);
        if (i >= 0) {
            model.setProperty(i, "detailsExpanded", on);
        }
    }

    function clear() {
        pause.stop();
        if (shown.length > 0) {
            beforeSync();
            shown = [];
            model.clear();
            afterSync();
        }
    }

    onActiveChanged: {
        if (!active) {
            clear();
        } else if (completed) {
            sync();
        }
    }

    // When active from the start, read is only surely bound here.
    Component.onCompleted: {
        completed = true;
        sync();
    }
}
