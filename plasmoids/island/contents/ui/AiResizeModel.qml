import QtQml

QtObject {
    id: model

    property real minWidth: 0
    property real minHeight: 0
    property real maxWidth: 600
    property real maxHeight: 800
    property real availableWidth: 0
    property real availableHeight: 0
    property real userWidth: -1
    property real userHeight: -1

    readonly property real upperWidth: Math.max(minWidth, Math.min(maxWidth, availableWidth))
    readonly property real upperHeight: Math.max(minHeight, Math.min(maxHeight, availableHeight))
    readonly property real effectiveWidth: Math.round(
        Math.max(minWidth, Math.min(upperWidth, userWidth < 0 ? minWidth : userWidth))
    )
    readonly property real effectiveHeight: Math.round(
        Math.max(minHeight, Math.min(upperHeight, userHeight < 0 ? minHeight : userHeight))
    )
    readonly property bool dragging: _dragging

    signal dragCompleted(int width, int height)

    property bool _dragging: false
    property bool _dragMoved: false
    property real _startWidth: 0
    property real _startHeight: 0

    function begin() {
        _startWidth = effectiveWidth
        _startHeight = effectiveHeight
        _dragMoved = false
        _dragging = true
    }

    function dragTo(edge, dx, dy) {
        if (!_dragging)
            return
        let widthFactor = 0
        let changesHeight = false
        if (edge === "right") {
            widthFactor = 2
        } else if (edge === "left") {
            widthFactor = -2
        } else if (edge === "bottom") {
            changesHeight = true
        } else if (edge === "bottomRight") {
            widthFactor = 2
            changesHeight = true
        } else if (edge === "bottomLeft") {
            widthFactor = -2
            changesHeight = true
        } else {
            return
        }
        _dragMoved = true
        // Remember both final dimensions on first single-edge drag without clobbering an existing axis preference.
        if (widthFactor !== 0) {
            userWidth = Math.max(minWidth, Math.min(upperWidth, _startWidth + widthFactor * dx))
            if (userHeight < 0)
                userHeight = _startHeight
        }
        if (changesHeight) {
            userHeight = Math.max(minHeight, Math.min(upperHeight, _startHeight + dy))
            if (userWidth < 0)
                userWidth = _startWidth
        }
    }

    function end() {
        if (!_dragging)
            return
        _dragging = false
        const moved = _dragMoved
        _dragMoved = false
        if (moved && userWidth > 0 && userHeight > 0) {
            userWidth = Math.round(userWidth)
            userHeight = Math.round(userHeight)
            dragCompleted(userWidth, userHeight)
        }
    }

    function reset() {
        _dragMoved = false
        userWidth = -1
        userHeight = -1
    }
}
