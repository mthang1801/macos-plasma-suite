import QtQuick

// Watches the pointer over its parent, to tell a pointer that moved from a row
// that appeared under a resting one. What lies under it keeps its hover.
HoverHandler {
    id: watch

    // The watcher that remembers the place for this one.
    property HoverHandler store: watch
    property var at: null

    signal movedTo(point where)

    function see(where) {
        const rested = at !== null && Math.abs(where.x - at.x) < 0.1 && Math.abs(where.y - at.y) < 0.1
        at = Qt.point(where.x, where.y)
        if (!rested)
            movedTo(where)
    }

    onPointChanged: if (hovered) store.see(point.scenePosition)
}
