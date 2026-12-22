import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import Qt.labs.qmlmodels
import "shared" as Glass

ColumnLayout {
    id: contentRoot

    required property var notifCtrl
    property var nowDate: new Date()
    property bool use24Hour: false
    property bool showCalendarWidget: true
    property bool weekStartsMonday: true
    property bool showWeatherWidget: true
    property bool showDevicesWidget: true
    property bool showWorldClocksWidget: true
    property string worldClockZones: "Ho Chi Minh=Asia/Ho_Chi_Minh,Tokyo=Asia/Tokyo,London=Europe/London,New York=America/New_York"
    property int glassIntensity: 1
    property int tintMode: 0
    property bool panelOpen: false

    readonly property string emptyKey: "empty"

    // nowDate, as far as it is shown: it stands still while the panel is closed.
    property var shownDate: new Date()

    signal closeRequested()

    readonly property bool hasAnyWidget: showCalendarWidget
        || showWeatherWidget
        || showDevicesWidget
        || showWorldClocksWidget

    readonly property string headerDateTitle: {
        const dt = shownDate || new Date();
        try {
            return dt.toLocaleDateString(Qt.locale(), "dddd, MMM d");
        } catch (e) {
            return dt.toDateString();
        }
    }

    readonly property string headerTimeSubtitle: {
        const dt = shownDate || new Date();
        const rawH = dt.getHours();
        const mm = String(dt.getMinutes()).padStart(2, "0");
        if (use24Hour) {
            return String(rawH).padStart(2, "0") + ":" + mm;
        }
        const ampm = rawH >= 12 ? "PM" : "AM";
        const h12 = rawH % 12 === 0 ? 12 : (rawH % 12);
        return h12 + ":" + mm + " " + ampm;
    }

    function formatRelativeTime(timeMs, refNow) {
        if (!(timeMs > 0)) {
            return "";
        }
        const dt = new Date(timeMs);
        const diffSec = Math.max(0, Math.floor(((refNow ? refNow.getTime() : Date.now()) - dt.getTime()) / 1000));
        if (diffSec < 45) return i18n("now");
        const diffMin = Math.floor(diffSec / 60);
        if (diffMin < 60) return i18n("%1m ago", diffMin);
        const diffHr = Math.floor(diffMin / 60);
        if (diffHr < 24) return i18n("%1h ago", diffHr);
        return String(dt.getHours()).padStart(2, "0") + ":" + String(dt.getMinutes()).padStart(2, "0");
    }

    spacing: 12

    Binding {
        target: contentRoot
        property: "shownDate"
        value: contentRoot.nowDate
        when: contentRoot.panelOpen
        restoreMode: Binding.RestoreNone
    }

    NotificationRows {
        id: notificationRows
        active: contentRoot.panelOpen
        // The "no notifications" card is a row too: a ListView without rows goes to its beginning
        // at every layout, also while someone looks at the widgets below.
        read: function() {
            const list = contentRoot.notifCtrl ? contentRoot.notifCtrl.readRows() : [];
            return list.length > 0 ? list : [{ key: contentRoot.emptyKey }];
        }
        onBeforeSync: scrollView.savePlace()
        onAfterSync: scrollView.restorePlace()
    }

    Connections {
        target: contentRoot.notifCtrl
        function onRowsChanged() { notificationRows.schedule(); }
    }

    // === Drawer Header: Date + Focus (DND) + Settings ===
    RowLayout {
        Layout.fillWidth: true
        spacing: 8

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 1

            Label {
                Layout.fillWidth: true
                text: contentRoot.headerDateTitle
                font.pixelSize: 16
                font.weight: Font.Bold
                color: Glass.GlassTokens.textPrimary
                elide: Text.ElideRight
            }

            Label {
                Layout.fillWidth: true
                text: contentRoot.headerTimeSubtitle
                font.pixelSize: 11
                color: Glass.GlassTokens.textMuted
            }
        }

        // Focus / Do Not Disturb Toggle Pill
        Rectangle {
            readonly property bool active: contentRoot.notifCtrl ? contentRoot.notifCtrl.dndActive : false

            implicitWidth: Math.round(dndRow.implicitWidth + 18)
            implicitHeight: 28
            radius: 14
            color: active
                ? (dndMouse.containsMouse ? "#6E6CF0" : "#5E5CE6")
                : (dndMouse.containsMouse
                    ? Glass.GlassTokens.pillActiveFill(contentRoot.glassIntensity)
                    : Glass.GlassTokens.pillHoverFill(contentRoot.glassIntensity))
            border.width: 1
            border.color: active
                ? Qt.rgba(0.80, 0.80, 1.0, 0.55)
                : Glass.GlassTokens.outerBorderColor(contentRoot.glassIntensity)

            Behavior on color {
                ColorAnimation { duration: Glass.GlassTokens.animFast }
            }

            RowLayout {
                id: dndRow
                anchors.centerIn: parent
                spacing: 5

                Kirigami.Icon {
                    Layout.preferredWidth: 13
                    Layout.preferredHeight: 13
                    source: "notifications-disabled-symbolic"
                    isMask: true
                    color: parent.parent.active ? "#FFFFFF" : Glass.GlassTokens.textPrimary
                }

                Label {
                    text: parent.parent.active ? i18n("Focus On") : i18n("Focus")
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    color: parent.parent.active ? "#FFFFFF" : Glass.GlassTokens.textPrimary
                }
            }

            MouseArea {
                id: dndMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    if (contentRoot.notifCtrl) {
                        contentRoot.notifCtrl.toggleDnd();
                    }
                }
            }
        }

        // Open System Notification Settings
        Rectangle {
            implicitWidth: 28
            implicitHeight: 28
            radius: 14
            color: cfgMouse.containsMouse
                ? Glass.GlassTokens.pillActiveFill(contentRoot.glassIntensity)
                : Glass.GlassTokens.pillHoverFill(contentRoot.glassIntensity)
            border.width: 1
            border.color: Glass.GlassTokens.outerBorderColor(contentRoot.glassIntensity)

            Kirigami.Icon {
                anchors.centerIn: parent
                width: 14
                height: 14
                source: "configure-symbolic"
                isMask: true
                color: Glass.GlassTokens.textSecondary
            }

            MouseArea {
                id: cfgMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    if (contentRoot.notifCtrl) {
                        contentRoot.notifCtrl.runCommand("kcmshell6 kcm_notifications");
                    }
                    contentRoot.closeRequested();
                }
            }
        }
    }

    // === Scrollable Notifications + Widgets Feed ===
    ListView {
        id: scrollView
        Layout.fillWidth: true
        Layout.fillHeight: true
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        spacing: 10
        cacheBuffer: 160
        currentIndex: -1
        model: notificationRows.rows

        // Some styles keep an unneeded scroll bar "visible", so its size decides.
        readonly property bool scrollable: vScroll.visible && vScroll.size < 1
        readonly property real cardWidth: Math.max(200, width - (scrollable ? Math.ceil(vScroll.width + 6) : 2))

        // The first card on screen before the list changed, its place, and the keys from there on;
        // null at the beginning and while closed.
        property var place: null

        // ListView holds still the first card it has built, which can be above the view, and moves
        // its origin when rows change there. So note what is on screen and put it back afterwards.
        function savePlace() {
            place = null;
            // Without rows the panel is just opening, and starts at the top.
            if (atYBeginning || count === 0 || !contentRoot.panelOpen) {
                return;
            }
            const offset = contentY - originY;
            for (let i = 0; i < count; ++i) {
                // The "no notifications" card goes with the first message: hold the widgets still.
                if (notificationRows.rows.get(i).key === contentRoot.emptyKey) {
                    break;
                }
                const item = itemAtIndex(i);
                if (!place && item && item.y + item.height > contentY) {
                    place = { y: item.y - contentY, offset: offset, keys: [] };
                }
                place?.keys.push(notificationRows.rows.get(i).key);
            }
            // Below the last card there are only the widgets.
            if (!place && footerItem) {
                place = { y: footerItem.y - contentY, offset: offset, keys: [] };
            }
        }

        // A card's height follows new text only at the next polish: do that now.
        function settleCards() {
            headerItem?.settleHeight();
            forceLayout();
            for (let i = 0; i < count; ++i) {
                itemAtIndex(i)?.settleHeight();
            }
            forceLayout();
        }

        function restorePlace() {
            if (!contentRoot.panelOpen) {
                // A hidden window has no next frame that would remove the cards.
                forceLayout();
                return;
            }
            settleCards();
            if (!place) {
                positionViewAtBeginning();
                return;
            }
            // If the first card is gone, the next one that is left moves up into its place.
            const key = place.keys.find(function(k) { return notificationRows.indexOf(k) >= 0; });
            let item = footerItem;
            if (key === undefined && place.keys.length > 0) {
                // Nothing that was on screen is left: stay as far down as before.
                contentY = originY + place.offset;
                returnToBounds();
                return;
            }
            if (key !== undefined) {
                const i = notificationRows.indexOf(key);
                if (!itemAtIndex(i)) {
                    positionViewAtIndex(i, ListView.Beginning);
                    settleCards();
                }
                item = itemAtIndex(i);
            }
            // Setting contentY stops a flick, so only when the view really moved. A window without a
            // size builds no cards.
            if (item && Math.abs(item.y - contentY - place.y) > 0.5) {
                contentY = item.y - place.y;
                returnToBounds();
            }
        }

        ScrollBar.vertical: ScrollBar {
            id: vScroll
            policy: ScrollBar.AsNeeded
        }

        // ListView.spacing stops at the header and the footer: they bring their own gaps.
        header: Item {
            width: scrollView.cardWidth
            height: headerCol.implicitHeight + 10

            function settleHeight() {
                headerCol.ensurePolished();
            }

            ColumnLayout {
                id: headerCol
                width: parent.width
                spacing: 10

                // --- Notifications Header ---
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 6

                    Label {
                        text: i18n("Notifications")
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: Glass.GlassTokens.textSecondary
                    }

                    Rectangle {
                        visible: Boolean(contentRoot.notifCtrl && contentRoot.notifCtrl.notifCount > 0)
                        implicitWidth: Math.max(18, Math.round(cntLbl.implicitWidth + 10))
                        implicitHeight: 17
                        radius: 9
                        color: Glass.GlassTokens.pillHoverFill(contentRoot.glassIntensity)

                        Label {
                            id: cntLbl
                            anchors.centerIn: parent
                            text: contentRoot.notifCtrl ? String(contentRoot.notifCtrl.notifCount) : "0"
                            font.pixelSize: 10
                            font.weight: Font.DemiBold
                            color: Glass.GlassTokens.textSecondary
                        }
                    }

                    Item {
                        Layout.fillWidth: true
                    }

                    Rectangle {
                        visible: Boolean(contentRoot.notifCtrl && contentRoot.notifCtrl.notifCount > 0)
                        implicitWidth: Math.round(clearLbl.implicitWidth + 16)
                        implicitHeight: 22
                        radius: 11
                        color: clearMouse.containsMouse
                            ? Glass.GlassTokens.pillActiveFill(contentRoot.glassIntensity)
                            : Glass.GlassTokens.pillHoverFill(contentRoot.glassIntensity)
                        border.width: 1
                        border.color: Glass.GlassTokens.outerBorderColor(contentRoot.glassIntensity)

                        Label {
                            id: clearLbl
                            anchors.centerIn: parent
                            text: i18n("Clear All")
                            font.pixelSize: 11
                            font.weight: Font.Medium
                            color: Glass.GlassTokens.textPrimary
                        }

                        MouseArea {
                            id: clearMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                if (contentRoot.notifCtrl) {
                                    contentRoot.notifCtrl.clearAll();
                                }
                            }
                        }
                    }
                }
            }
        }

        delegate: DelegateChooser {
            role: "key"

            DelegateChoice {
                roleValue: contentRoot.emptyKey

                NotificationEmptyCard {
                    width: scrollView.cardWidth
                    intensity: contentRoot.glassIntensity
                    tintMode: contentRoot.tintMode
                    dndActive: Boolean(contentRoot.notifCtrl && contentRoot.notifCtrl.dndActive)
                }
            }

            DelegateChoice {
                // The wrapper indents the cards of a group.
                Item {
                    id: slot
                    required property var model

                    width: scrollView.cardWidth
                    height: notifCard.implicitHeight

                    function settleHeight() {
                        cardCol.ensurePolished();
                        // The buttons wrap only once the Flow has its width, and change the height again.
                        actionFlow.forceLayout();
                        cardCol.ensurePolished();
                    }

                    // ListView places a new card by its height now; wrapped text would make it grow later,
                    // and the view would jump while scrolling up.
                    Component.onCompleted: settleHeight()

                    Glass.GlassSurface {
                        id: notifCard

                        readonly property string rowKey: model.key
                        readonly property bool isGroupRow: model.isGroup
                        readonly property bool isIPhone: !isGroupRow && appName.startsWith("iPhone · ")
                        readonly property bool detailsExpanded: model.detailsExpanded
                        readonly property bool isChildRow: model.isInGroup
                        readonly property bool groupExpanded: model.groupExpanded
                        readonly property int groupCount: model.groupCount
                        readonly property string appName: model.appName
                        readonly property string summaryText: model.summary
                        readonly property string bodyText: model.body
                        readonly property string iconSource: model.iconName
                        readonly property string timeText: contentRoot.formatRelativeTime(model.timeMs, contentRoot.shownDate)
                        readonly property bool isCritical: model.critical
                        readonly property bool canClose: model.closable
                        readonly property bool canInvokeDefault: model.hasDefaultAction
                        readonly property var actions: JSON.parse(model.actionsJson || "[]")
                        readonly property var actNames: actions.map(function(action) { return action.name; })

                        // Never infer navigation from a translated label or the first button.
                        readonly property string openAction: {
                            for (const name of actNames) {
                                if (/^(open|view)([-_](message|mail|chat|conversation))?$/i.test(name)) {
                                    return name;
                                }
                            }
                            return "";
                        }
                        readonly property string desktopEntry: model.desktopEntry
                        readonly property bool canFocusApp: !isGroupRow && !canInvokeDefault && !openAction
                            && !isIPhone && !!contentRoot.notifCtrl
                            && !!contentRoot.notifCtrl.windowForEntry(desktopEntry)

                        // The calls below can destroy this card: read first, and do not touch it afterwards.
                        function invoke(actionId) {
                            const content = contentRoot;
                            const ctrl = content.notifCtrl;
                            const opensItem = actionId === null || actionId === openAction;
                            if (ctrl && ctrl.invokeAction(rowKey, actionId, content.Window.window) && opensItem) {
                                content.closeRequested();
                            }
                        }

                        function activate() {
                            const content = contentRoot;
                            if (isGroupRow) {
                                const rows = notificationRows;
                                content.notifCtrl.toggleGroup(rowKey);
                                rows.sync();
                                return;
                            }
                            if (isIPhone) {
                                notificationRows.setDetails(rowKey, !detailsExpanded);
                                return;
                            }
                            if (canInvokeDefault || openAction) {
                                invoke(canInvokeDefault ? null : openAction);
                            } else if (canFocusApp && content.notifCtrl.focusApplication(desktopEntry)) {
                                content.closeRequested();
                            }
                        }

                        x: isChildRow ? 10 : 0
                        width: parent.width - x
                        intensity: contentRoot.glassIntensity
                        tintMode: contentRoot.tintMode
                        fillOpacity: Glass.GlassTokens.isDark ? 0.36 : 0.46
                        radius: 16
                        enablePointerSheen: false
                        implicitHeight: Math.round(cardCol.implicitHeight + 20)

                        // Optional urgency left indicator
                        Rectangle {
                            visible: notifCard.isCritical
                            anchors.left: parent.left
                            anchors.leftMargin: 4
                            anchors.top: parent.top
                            anchors.topMargin: 10
                            anchors.bottom: parent.bottom
                            anchors.bottomMargin: 10
                            width: 3
                            radius: 2
                            color: Glass.GlassTokens.destructiveColor
                        }

                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: (notifCard.isGroupRow || notifCard.isIPhone || notifCard.canInvokeDefault
                                || notifCard.openAction || notifCard.canFocusApp)
                                ? Qt.PointingHandCursor : Qt.ArrowCursor
                            onClicked: notifCard.activate()
                            ToolTip.visible: containsMouse && notifCard.canFocusApp
                            ToolTip.delay: 600
                            ToolTip.text: i18n("Switch to %1", notifCard.appName)
                        }

                        ColumnLayout {
                            id: cardCol
                            anchors.fill: parent
                            anchors.margins: 10
                            spacing: 5

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 7

                                Kirigami.Icon {
                                    Layout.preferredWidth: 16
                                    Layout.preferredHeight: 16
                                    source: notifCard.iconSource
                                }

                                Label {
                                    Layout.fillWidth: true
                                    text: notifCard.appName
                                    font.pixelSize: 11
                                    font.weight: Font.DemiBold
                                    color: Glass.GlassTokens.textSecondary
                                    elide: Text.ElideRight
                                }

                                Label {
                                    visible: notifCard.timeText.length > 0
                                    text: notifCard.timeText
                                    font.pixelSize: 10
                                    color: Glass.GlassTokens.textMuted
                                }

                                Rectangle {
                                    visible: notifCard.isGroupRow || notifCard.isIPhone
                                    implicitWidth: Math.round(grpLbl.implicitWidth + 12)
                                    implicitHeight: 18
                                    radius: 9
                                    color: Glass.GlassTokens.pillHoverFill(contentRoot.glassIntensity)

                                    Label {
                                        id: grpLbl
                                        anchors.centerIn: parent
                                        text: {
                                            if (notifCard.isGroupRow) {
                                                return notifCard.groupExpanded ? i18n("Collapse") : i18n("Expand (%1)", notifCard.groupCount);
                                            }
                                            return notifCard.detailsExpanded ? i18n("Show less") : i18n("Details");
                                        }
                                        font.pixelSize: 10
                                        font.weight: Font.Medium
                                        color: Glass.GlassTokens.textSecondary
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: notifCard.activate()
                                    }
                                }

                                Rectangle {
                                    visible: notifCard.canClose
                                    implicitWidth: 18
                                    implicitHeight: 18
                                    radius: 9
                                    color: closeBtnMouse.containsMouse
                                        ? Glass.GlassTokens.pillActiveFill(contentRoot.glassIntensity)
                                        : "transparent"

                                    Label {
                                        anchors.centerIn: parent
                                        text: "×"
                                        font.pixelSize: 13
                                        font.weight: Font.Medium
                                        color: Glass.GlassTokens.textMuted
                                    }

                                    MouseArea {
                                        id: closeBtnMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            if (contentRoot.notifCtrl) {
                                                contentRoot.notifCtrl.closeRow(notifCard.rowKey);
                                            }
                                        }
                                    }
                                }
                            }

                            Label {
                                visible: notifCard.summaryText.length > 0
                                Layout.fillWidth: true
                                text: notifCard.summaryText
                                textFormat: Text.PlainText
                                font.pixelSize: 12
                                font.weight: Font.DemiBold
                                color: Glass.GlassTokens.textPrimary
                                wrapMode: Text.Wrap
                                maximumLineCount: notifCard.detailsExpanded ? undefined : 2
                                elide: notifCard.detailsExpanded ? Text.ElideNone : Text.ElideRight
                            }

                            Label {
                                visible: notifCard.bodyText.length > 0
                                Layout.fillWidth: true
                                text: notifCard.bodyText
                                textFormat: Text.PlainText
                                font.pixelSize: 11
                                color: Glass.GlassTokens.textSecondary
                                wrapMode: Text.Wrap
                                maximumLineCount: notifCard.detailsExpanded ? undefined : 3
                                elide: notifCard.detailsExpanded ? Text.ElideNone : Text.ElideRight
                            }

                            Label {
                                visible: notifCard.detailsExpanded
                                text: model.createdMs > 0 ? new Date(model.createdMs).toLocaleString(Qt.locale(), Locale.ShortFormat) : ""
                                font.pixelSize: 10
                                color: Glass.GlassTokens.textMuted
                            }

                            Flow {
                                id: actionFlow
                                visible: notifCard.actions.length > 0
                                Layout.fillWidth: true
                                Layout.topMargin: 2
                                spacing: 6

                                Repeater {
                                    model: notifCard.actions.length

                                    Rectangle {
                                        required property int index
                                        readonly property string actionId: notifCard.actions[index]?.name ?? ""
                                        readonly property string actionLabel: notifCard.actions[index]?.label ?? ""

                                        implicitWidth: Math.round(actTxt.implicitWidth + 16)
                                        implicitHeight: 22
                                        radius: 11
                                        color: actMouse.containsMouse
                                            ? Glass.GlassTokens.pillActiveFill(contentRoot.glassIntensity)
                                            : Glass.GlassTokens.pillHoverFill(contentRoot.glassIntensity)
                                        border.width: 1
                                        border.color: Glass.GlassTokens.outerBorderColor(contentRoot.glassIntensity)

                                        Label {
                                            id: actTxt
                                            anchors.centerIn: parent
                                            text: parent.actionLabel
                                            font.pixelSize: 11
                                            font.weight: Font.Medium
                                            color: Glass.GlassTokens.textPrimary
                                        }

                                        MouseArea {
                                            id: actMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: notifCard.invoke(parent.actionId)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        footer: Item {
            width: scrollView.cardWidth
            height: contentRoot.hasAnyWidget ? widgetCol.implicitHeight + 12 : 0

            // --- Widgets Stack ---
            ColumnLayout {
                id: widgetCol
                visible: contentRoot.hasAnyWidget
                y: 12
                width: parent.width
                spacing: 8

                Label {
                    Layout.fillWidth: true
                    text: i18n("Widgets")
                    font.pixelSize: 12
                    font.weight: Font.DemiBold
                    color: Glass.GlassTokens.textSecondary
                }

                CalendarWidgetCard {
                    visible: contentRoot.showCalendarWidget
                    Layout.fillWidth: true
                    weekStartsMonday: contentRoot.weekStartsMonday
                    glassIntensity: contentRoot.glassIntensity
                    tintMode: contentRoot.tintMode
                    nowDate: contentRoot.shownDate
                }

                WeatherWidgetCard {
                    visible: contentRoot.showWeatherWidget
                    Layout.fillWidth: true
                    weatherData: contentRoot.notifCtrl ? contentRoot.notifCtrl.weatherData : ({})
                    glassIntensity: contentRoot.glassIntensity
                    tintMode: contentRoot.tintMode
                    onRefreshRequested: {
                        if (contentRoot.notifCtrl) {
                            contentRoot.notifCtrl.refreshWeather(true);
                        }
                    }
                }

                DevicesWidgetCard {
                    visible: contentRoot.showDevicesWidget
                    Layout.fillWidth: true
                    hasBattery: contentRoot.notifCtrl ? contentRoot.notifCtrl.hasBattery : false
                    batteryPercent: contentRoot.notifCtrl ? contentRoot.notifCtrl.batteryPercent : 0
                    batteryPluggedIn: contentRoot.notifCtrl ? contentRoot.notifCtrl.batteryPluggedIn : false
                    btDevices: contentRoot.notifCtrl ? contentRoot.notifCtrl.btDevices : []
                    kdeConnectDevices: contentRoot.notifCtrl ? contentRoot.notifCtrl.kdeConnectDevices : []
                    glassIntensity: contentRoot.glassIntensity
                    tintMode: contentRoot.tintMode
                }

                WorldClockWidgetCard {
                    visible: contentRoot.showWorldClocksWidget
                    Layout.fillWidth: true
                    zonesConfig: contentRoot.worldClockZones
                    zoneOffsets: contentRoot.notifCtrl ? contentRoot.notifCtrl.worldClockOffsets : ({})
                    use24Hour: contentRoot.use24Hour
                    nowDate: contentRoot.shownDate
                    glassIntensity: contentRoot.glassIntensity
                    tintMode: contentRoot.tintMode
                }
            }
        }
    }
}
