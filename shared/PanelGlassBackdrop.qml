import QtQuick
import "."

Item {
    id: hook

    visible: false

    property Item anchorItem: null
    property bool active: true
    property int intensity: 1
    property real glassOpacity: 0.18
    property int tintMode: 0
    property int customRadius: -1
    property bool hidePanelBlurCompletely: false

    property Item panelRoot: null
    property Item containmentParent: null
    property var panelBgItems: []
    property Item backdropInstance: null
    property int retryCount: 0

    Timer {
        id: retryTimer
        interval: 150
        repeat: false
        onTriggered: hook.attachToPanel()
    }

    Component {
        id: backdropComponent

        GlassSurface {
            anchors.fill: parent
            z: -100
            isPanelBar: true
            enablePointerSheen: false
            visible: hook.active && !hook.hidePanelBlurCompletely
            intensity: hook.intensity
            fillOpacity: hook.glassOpacity
            tintMode: hook.tintMode
            radius: hook.customRadius >= 0
                ? hook.customRadius
                : ((hook.panelRoot && hook.panelRoot.floatingness !== undefined && hook.panelRoot.floatingness > 0.01)
                    ? 12
                    : 0)
        }
    }

    // Bind opacity=0 without toggling visible=false so Panel.qml keeps KWin Blur mask active
    Repeater {
        model: hook.panelBgItems

        Item {
            required property var modelData
            visible: false

            Binding {
                target: modelData
                property: "opacity"
                value: 0
                when: hook.active && hook.backdropInstance !== null
                restoreMode: Binding.RestoreBindingOrValue
            }

            Binding {
                target: modelData
                property: "visible"
                value: false
                when: hook.active && hook.hidePanelBlurCompletely
                restoreMode: Binding.RestoreBindingOrValue
            }
        }
    }

    Connections {
        target: hook.anchorItem
        function onParentChanged() {
            if (hook.active && hook.backdropInstance === null) {
                hook.retryCount = 0;
                hook.attachToPanel();
            }
        }
    }

    onAnchorItemChanged: {
        retryCount = 0;
        attachToPanel();
    }

    onActiveChanged: {
        if (!active) {
            detachBackdrop();
        } else {
            retryCount = 0;
            attachToPanel();
        }
    }

    Component.onCompleted: attachToPanel()
    Component.onDestruction: detachBackdrop()

    function detachBackdrop() {
        retryTimer.stop();
        if (backdropInstance) {
            backdropInstance.destroy();
            backdropInstance = null;
        }
        panelBgItems = [];
        panelRoot = null;
        containmentParent = null;
    }

    function attachToPanel() {
        if (!active || !anchorItem) {
            detachBackdrop();
            return;
        }

        let cur = anchorItem.parent;
        let prev = anchorItem;
        let foundRoot = null;
        let foundContainmentParent = null;
        let matched = [];

        while (cur) {
            const candidates = [];
            const kids = cur.children;
            if (kids) {
                for (let i = 0; i < kids.length; ++i) {
                    const child = kids[i];
                    if (child && child.imagePath !== undefined
                            && String(child.imagePath).indexOf("panel-background") !== -1) {
                        candidates.push(child);
                    }
                }
            }
            // Match Panel.qml root (has floatingness property) rather than inner containment drop-area items
            if (candidates.length > 0 && prev && cur.floatingness !== undefined) {
                foundRoot = cur;
                foundContainmentParent = prev;
                matched = candidates;
                break;
            }
            prev = cur;
            cur = cur.parent;
        }

        if (!foundRoot || !foundContainmentParent) {
            if (retryCount < 15) {
                retryCount += 1;
                retryTimer.restart();
            }
            return;
        }

        panelRoot = foundRoot;
        containmentParent = foundContainmentParent;
        panelBgItems = matched;

        if (!backdropInstance || backdropInstance.parent !== containmentParent) {
            if (backdropInstance) {
                backdropInstance.destroy();
                backdropInstance = null;
            }
            backdropInstance = backdropComponent.createObject(containmentParent);
        }
    }
}
