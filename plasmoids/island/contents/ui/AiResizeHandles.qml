import QtQuick

Item {
    id: handles
    anchors.fill: parent

    required property AiResizeModel model
    property bool active: false
    property real windowOriginX: 0

    onActiveChanged: {
        if (!active && model && model.dragging)
            model.end()
    }

    Component.onDestruction: {
        if (model && model.dragging)
            model.end()
    }

    component ResizeStrip: Item {
        id: strip
        required property string edge
        required property int cursor

        visible: handles.active

        HoverHandler {
            enabled: handles.active
            cursorShape: strip.cursor
        }

        DragHandler {
            id: dragHandler
            enabled: handles.active
            target: null
            dragThreshold: 0

            property real _startOriginX: 0
            property real _startSceneX: 0
            property real _startSceneY: 0

            function updateDrag() {
                if (active && handles.model) {
                    const dx = (handles.windowOriginX - _startOriginX) + (centroid.scenePosition.x - _startSceneX)
                    const dy = centroid.scenePosition.y - _startSceneY
                    handles.model.dragTo(strip.edge, dx, dy)
                }
            }

            onActiveChanged: {
                if (!handles.model)
                    return
                if (active) {
                    _startOriginX = handles.windowOriginX
                    _startSceneX = centroid.scenePressPosition.x
                    _startSceneY = centroid.scenePressPosition.y
                    handles.model.begin()
                    const dx = (handles.windowOriginX - _startOriginX) + (centroid.scenePosition.x - _startSceneX)
                    const dy = centroid.scenePosition.y - _startSceneY
                    if (dx !== 0 || dy !== 0)
                        handles.model.dragTo(strip.edge, dx, dy)
                } else {
                    handles.model.end()
                }
            }

            // Listen to centroid too: returning straight to press position can keep translation at (0,0).
            onCentroidChanged: updateDrag()
            onTranslationChanged: updateDrag()
        }
    }

    ResizeStrip {
        objectName: "aiResizeLeft"
        edge: "left"
        cursor: Qt.SizeHorCursor
        x: 0
        y: 0
        width: 8
        height: Math.max(0, handles.height - 8)
    }

    ResizeStrip {
        objectName: "aiResizeRight"
        edge: "right"
        cursor: Qt.SizeHorCursor
        x: handles.width - 8
        y: 0
        width: 8
        height: Math.max(0, handles.height - 8)
    }

    ResizeStrip {
        objectName: "aiResizeBottom"
        edge: "bottom"
        cursor: Qt.SizeVerCursor
        x: 8
        y: handles.height - 8
        width: Math.max(0, handles.width - 16)
        height: 8
    }

    ResizeStrip {
        objectName: "aiResizeBottomLeft"
        edge: "bottomLeft"
        cursor: Qt.SizeBDiagCursor
        x: 0
        y: handles.height - 8
        width: 8
        height: 8
    }

    ResizeStrip {
        objectName: "aiResizeBottomRight"
        edge: "bottomRight"
        cursor: Qt.SizeFDiagCursor
        x: handles.width - 8
        y: handles.height - 8
        width: 8
        height: 8
    }
}
