import QtQuick

// One object of macosglass-agent, or nothing: on a Plasma without the D-Bus QML module, or without the
// agent, `ready` stays false and the widget goes on with its Python helper.
Item {
    id: link

    visible: false

    required property string objectPath
    required property string interfaceName
    property url objectUrl: Qt.resolvedUrl("AgentObject.qml")

    readonly property bool ready: object !== null && object.ready
    readonly property var values: object !== null ? object.values : ({})
    // At the start only: the agent may still answer. While it does, no helper needs to be started.
    property bool waiting: true

    // As in AgentObject.qml.
    signal updated(var changedValues)

    property QtObject object: null

    function call(member, args, limit, done, late) {
        if (object !== null) {
            object.call(member, args, limit, done, late);
        } else {
            Qt.callLater(done, null, "no D-Bus");
        }
    }

    function decide() {
        if (object === null || object.ready || object.absent) {
            waiting = false;
        }
    }

    Timer {
        interval: 500
        running: link.waiting
        onTriggered: link.waiting = false
    }

    Connections {
        target: link.object

        // First those who ask what the agent says, then `waiting`: nobody starts a helper in between.
        function onUpdated(changedValues) {
            link.updated(changedValues);
            link.decide();
        }

        function onAbsentChanged() {
            link.decide();
        }
    }

    Component.onCompleted: {
        // Not a Loader: that warns when the module is missing.
        const component = Qt.createComponent(objectUrl);
        if (component.status === Component.Ready) {
            object = component.createObject(link, { objectPath: objectPath, interfaceName: interfaceName });
        }
        decide();
    }
}
