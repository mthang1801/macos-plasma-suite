import QtQuick
import QtQuick.Window
import org.kde.plasma.core as PlasmaCore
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
    property bool clearGlassRim: false
    property bool showBorder: true
    property int bottomAlignedHeight: -1
    property int targetPanelThickness: 0

    property Item panelRoot: null
    property Item containmentParent: null
    property var panelBgItems: []
    property Item primaryBgItem: null
    property Item floatingBgItem: null
    property Item backdropInstance: null
    property int retryCount: 0
    property real anchorTopInPanel: 0
    readonly property var panelContainmentPlasmoid: (panelRoot && panelRoot.containment && panelRoot.containment.plasmoid)
        ? panelRoot.containment.plasmoid
        : null
    readonly property bool panelReady: panelRoot !== null && primaryBgItem !== null
    readonly property real panelWindowHeight: panelRoot ? panelRoot.height : 0
    readonly property real panelHorizPadding: panelRoot ? (Number(panelRoot.leftPadding || 0) + Number(panelRoot.rightPadding || 0)) : 0
    readonly property real panelThickness: panelRoot ? Math.max(0, panelRoot.height - Number(panelRoot.fixedTopFloatingPadding || 0) - Number(panelRoot.fixedBottomFloatingPadding || 0)) : 0
    readonly property real pillBottomY: panelRoot ? (panelRoot.height - Math.round(Number(panelRoot.fixedBottomFloatingPadding || 0) * Number(panelRoot.floatingness !== undefined ? panelRoot.floatingness : 0))) : 0
    readonly property real targetPillHeight: (bottomAlignedHeight > 0 && panelThickness > 0) ? Math.min(panelThickness, bottomAlignedHeight) : panelThickness
    readonly property bool shouldShrinkBottomPill: hook.active
        && !hook.hidePanelBlurCompletely
        && hook.bottomAlignedHeight > 0
        && hook.floatingBgItem !== null
        && hook.panelRoot !== null
        && hook.panelRoot.bottomEdge === true
        && hook.targetPillHeight > 0
        && hook.targetPillHeight < hook.panelThickness
    readonly property real glassPillTop: primaryBgItem ? primaryBgItem.y : 0
    readonly property real glassPillHeight: primaryBgItem ? primaryBgItem.height : 0
    readonly property real glassPillBottom: primaryBgItem ? (primaryBgItem.y + primaryBgItem.height) : 0

    Timer {
        id: retryTimer
        interval: 150
        repeat: false
        onTriggered: hook.attachToPanel()
    }

    Component {
        id: backdropComponent

        GlassSurface {
            x: hook.primaryBgItem ? hook.primaryBgItem.x : 0
            y: hook.primaryBgItem ? hook.primaryBgItem.y : 0
            width: hook.primaryBgItem ? hook.primaryBgItem.width : (parent ? parent.width : 0)
            height: hook.primaryBgItem ? hook.primaryBgItem.height : (parent ? parent.height : 0)
            z: -1
            isPanelBar: true
            clearGlassRim: hook.clearGlassRim
            showBorder: hook.showBorder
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

    // Hide Plasma Panel blur/contrast/background cleanly in Pop-Out mode
    Binding {
        target: hook.panelContainmentPlasmoid
        property: "backgroundHints"
        value: PlasmaCore.Types.NoBackground
        when: hook.active && hook.hidePanelBlurCompletely && hook.panelContainmentPlasmoid !== null
        restoreMode: Binding.RestoreBindingOrValue
    }

    // Opt-in bottom-aligned glass pill height so floating bottom docks keep clear headroom above the glass rim
    Binding {
        target: hook.floatingBgItem
        property: "height"
        value: hook.targetPillHeight
        when: hook.shouldShrinkBottomPill
        restoreMode: Binding.RestoreBindingOrValue
    }

    Binding {
        target: hook.floatingBgItem
        property: "y"
        value: Math.max(0, hook.pillBottomY - hook.targetPillHeight)
        when: hook.shouldShrinkBottomPill
        restoreMode: Binding.RestoreBindingOrValue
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
            } else {
                hook.recomputeAnchorGeometry();
            }
        }
        function onYChanged() {
            hook.recomputeAnchorGeometry();
        }
        function onHeightChanged() {
            hook.recomputeAnchorGeometry();
        }
    }

    Connections {
        target: hook.panelRoot
        function onHeightChanged() {
            hook.recomputeAnchorGeometry();
        }
        function onFloatingnessChanged() {
            hook.recomputeAnchorGeometry();
        }
    }

    Connections {
        target: hook.primaryBgItem
        function onYChanged() {
            hook.recomputeAnchorGeometry();
        }
        function onHeightChanged() {
            hook.recomputeAnchorGeometry();
        }
    }

    Connections {
        target: hook.containmentParent
        function onYChanged() {
            hook.recomputeAnchorGeometry();
        }
        function onHeightChanged() {
            hook.recomputeAnchorGeometry();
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
            Qt.callLater(applyPanelThickness);
        }
    }

    onTargetPanelThicknessChanged: Qt.callLater(applyPanelThickness)

    Component.onCompleted: attachToPanel()
    Component.onDestruction: detachBackdrop()

    function applyPanelThickness() {
        if (!hook.active || hook.targetPanelThickness < 24 || !hook.panelRoot) {
            return;
        }
        const win = hook.panelRoot.Window.window;
        if (!win || win.thickness === undefined) {
            return;
        }
        const clamped = Math.max(24, Math.min(64, Math.round(hook.targetPanelThickness)));
        if (Math.round(Number(win.thickness)) !== clamped) {
            win.thickness = clamped;
        }
    }

    function recomputeAnchorGeometry() {
        if (!anchorItem || !panelRoot) {
            anchorTopInPanel = 0;
            return;
        }
        const pt = anchorItem.mapToItem(panelRoot, 0, 0);
        if (pt && isFinite(pt.y)) {
            anchorTopInPanel = pt.y;
        }
    }

    function detachBackdrop() {
        retryTimer.stop();
        if (backdropInstance) {
            backdropInstance.destroy();
            backdropInstance = null;
        }
        panelBgItems = [];
        primaryBgItem = null;
        floatingBgItem = null;
        panelRoot = null;
        containmentParent = null;
        anchorTopInPanel = 0;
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
                            && child.width > 24 && child.height > 24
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
        const nonSolid = [];
        let chosenBg = matched.length > 0 ? matched[0] : null;
        let foundVisible = false;
        for (let i = 0; i < matched.length; ++i) {
            if (String(matched[i].imagePath).indexOf("solid/") === -1) {
                nonSolid.push(matched[i]);
            }
            if (!foundVisible && matched[i].visible) {
                chosenBg = matched[i];
                foundVisible = true;
            }
        }
        primaryBgItem = chosenBg;
        floatingBgItem = nonSolid.length >= 2 ? nonSolid[1] : chosenBg;

        if (!backdropInstance || backdropInstance.parent !== panelRoot) {
            if (backdropInstance) {
                backdropInstance.destroy();
                backdropInstance = null;
            }
            backdropInstance = backdropComponent.createObject(panelRoot);
        }

        recomputeAnchorGeometry();
        Qt.callLater(recomputeAnchorGeometry);
        Qt.callLater(applyPanelThickness);
    }
}
