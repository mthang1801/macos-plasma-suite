import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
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

    signal closeRequested()

    readonly property bool hasAnyWidget: showCalendarWidget
        || showWeatherWidget
        || showDevicesWidget
        || showWorldClocksWidget

    readonly property string headerDateTitle: {
        const dt = nowDate || new Date();
        try {
            return dt.toLocaleDateString(Qt.locale(), "dddd, MMM d");
        } catch (e) {
            return dt.toDateString();
        }
    }

    readonly property string headerTimeSubtitle: {
        const dt = nowDate || new Date();
        const rawH = dt.getHours();
        const mm = String(dt.getMinutes()).padStart(2, "0");
        if (use24Hour) {
            return String(rawH).padStart(2, "0") + ":" + mm;
        }
        const ampm = rawH >= 12 ? "PM" : "AM";
        const h12 = rawH % 12 === 0 ? 12 : (rawH % 12);
        return h12 + ":" + mm + " " + ampm;
    }

    function cleanNotificationBody(raw) {
        let s = String(raw || "");
        if (s.length === 0) {
            return "";
        }
        s = s.replace(/<\?xml[\s\S]*?\?>/gi, "");
        s = s.replace(/<br\s*\/?>/gi, "\n");
        s = s.replace(/<\/(?:p|div|li|tr)>/gi, "\n");
        s = s.replace(/<[^>]*>/g, "");
        s = s.replace(/&amp;/g, "&")
             .replace(/&lt;/g, "<")
             .replace(/&gt;/g, ">")
             .replace(/&quot;/g, "\"")
             .replace(/&#39;|&apos;/g, "'")
             .replace(/&nbsp;/g, " ");
        s = s.replace(/\n{3,}/g, "\n\n").trim();
        return s;
    }

    function formatRelativeTime(createdVal, updatedVal, refNow) {
        let dt = null;
        if (updatedVal instanceof Date && !isNaN(updatedVal.getTime()) && updatedVal.getFullYear() > 1970) {
            dt = updatedVal;
        } else if (createdVal instanceof Date && !isNaN(createdVal.getTime()) && createdVal.getFullYear() > 1970) {
            dt = createdVal;
        }
        if (!dt) {
            return "";
        }
        const diffSec = Math.max(0, Math.floor(((refNow ? refNow.getTime() : Date.now()) - dt.getTime()) / 1000));
        if (diffSec < 45) return i18n("now");
        const diffMin = Math.floor(diffSec / 60);
        if (diffMin < 60) return i18n("%1m ago", diffMin);
        const diffHr = Math.floor(diffMin / 60);
        if (diffHr < 24) return i18n("%1h ago", diffHr);
        return String(dt.getHours()).padStart(2, "0") + ":" + String(dt.getMinutes()).padStart(2, "0");
    }

    spacing: 12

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
    Flickable {
        id: scrollView
        Layout.fillWidth: true
        Layout.fillHeight: true
        contentWidth: width
        contentHeight: Math.round(feedCol.implicitHeight)
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        ScrollBar.vertical: ScrollBar {
            id: vScroll
            policy: ScrollBar.AsNeeded
        }

        ColumnLayout {
            id: feedCol
            width: Math.max(200, scrollView.width - (vScroll.visible ? Math.ceil(vScroll.width + 6) : 2))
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

            // --- Empty Notifications Card ---
            Glass.GlassSurface {
                visible: !contentRoot.notifCtrl || contentRoot.notifCtrl.notifCount === 0
                Layout.fillWidth: true
                intensity: contentRoot.glassIntensity
                tintMode: contentRoot.tintMode
                fillOpacity: Glass.GlassTokens.isDark ? 0.20 : 0.28
                radius: 16
                enablePointerSheen: false
                implicitHeight: Math.round(emptyCol.implicitHeight + 24)

                ColumnLayout {
                    id: emptyCol
                    anchors.centerIn: parent
                    width: parent.width - 28
                    spacing: 4

                    Kirigami.Icon {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.preferredWidth: 22
                        Layout.preferredHeight: 22
                        source: (contentRoot.notifCtrl && contentRoot.notifCtrl.dndActive)
                            ? "notifications-disabled-symbolic"
                            : "notifications-symbolic"
                        isMask: true
                        color: Glass.GlassTokens.textMuted
                    }

                    Label {
                        Layout.fillWidth: true
                        horizontalAlignment: Text.AlignHCenter
                        text: i18n("No New Notifications")
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: Glass.GlassTokens.textSecondary
                    }

                    Label {
                        Layout.fillWidth: true
                        horizontalAlignment: Text.AlignHCenter
                        text: (contentRoot.notifCtrl && contentRoot.notifCtrl.dndActive)
                            ? i18n("Focus is silencing desktop alerts")
                            : i18n("Recent desktop alerts will stack here")
                        font.pixelSize: 11
                        color: Glass.GlassTokens.textMuted
                        wrapMode: Text.WordWrap
                    }
                }
            }

            // --- Active & History Notifications Stack ---
            Repeater {
                model: contentRoot.notifCtrl ? contentRoot.notifCtrl.notificationsModel : null

                Glass.GlassSurface {
                    id: notifCard

                    // Do NOT declare `required property` here so Qt 6 injects `index` & QAbstractItemModel `model`
                    readonly property int cardRowIndex: index
                    readonly property bool isGroupRow: model.isGroup === true
                    readonly property bool isIPhone: !isGroupRow && appName.startsWith("iPhone · ")
                    property bool detailsExpanded: false
                    readonly property bool isChildRow: model.isInGroup === true
                    readonly property bool groupExpanded: model.isGroupExpanded === true
                    readonly property int groupCount: Math.max(0, Number(model.groupChildrenCount || 0))
                    readonly property string appName: String(model.applicationName || i18n("Notification"))
                    readonly property string summaryText: isGroupRow ? "" : String(model.summary || model.display || "")
                    readonly property string bodyText: isGroupRow ? "" : contentRoot.cleanNotificationBody(model.body)
                    readonly property string iconSource: {
                        const ico = String(model.iconName || "").trim();
                        if (ico.length > 0) return ico;
                        const appIco = String(model.applicationIconName || "").trim();
                        if (appIco.length > 0) return appIco;
                        return "preferences-desktop-notification-bell";
                    }
                    readonly property string timeText: contentRoot.formatRelativeTime(
                        model.created,
                        model.updated,
                        contentRoot.nowDate
                    )
                    readonly property bool isCritical: Number(model.urgency || 1) === 2
                    readonly property bool canClose: model.closable !== false
                    readonly property bool canInvokeDefault: !isGroupRow && model.hasDefaultAction === true
                    readonly property var actNames: isGroupRow ? [] : (model.actionNames || [])
                    readonly property var actLabels: model.actionLabels ? model.actionLabels : []

                    // Never infer navigation from a translated label or the first button.
                    readonly property string openAction: {
                        for (const name of actNames) {
                            if (/^(open|view)([-_](message|mail|chat|conversation))?$/i.test(name)) {
                                return name;
                            }
                        }
                        return "";
                    }
                    readonly property string desktopEntry: String(model.desktopEntry || "")
                    readonly property bool canFocusApp: !isGroupRow && !canInvokeDefault && !openAction
                        && !isIPhone && !!contentRoot.notifCtrl
                        && !!contentRoot.notifCtrl.windowForEntry(desktopEntry)

                    function invoke(actionId) {
                        const ctrl = contentRoot.notifCtrl;
                        const opensItem = actionId === null || actionId === openAction;
                        if (ctrl && ctrl.invokeAction(cardRowIndex, actionId, contentRoot.Window.window) && opensItem) {
                            contentRoot.closeRequested();
                        }
                    }

                    function activate() {
                        if (isGroupRow) {
                            model.isGroupExpanded = !groupExpanded;
                            return;
                        }
                        if (isIPhone) {
                            detailsExpanded = !detailsExpanded;
                            return;
                        }
                        if (canInvokeDefault || openAction) {
                            invoke(canInvokeDefault ? null : openAction);
                        } else if (canFocusApp && contentRoot.notifCtrl.focusApplication(desktopEntry)) {
                            contentRoot.closeRequested();
                        }
                    }

                    Layout.fillWidth: true
                    Layout.leftMargin: isChildRow ? 10 : 0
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
                                            contentRoot.notifCtrl.closeRow(notifCard.cardRowIndex);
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
                            text: model.created ? model.created.toLocaleString(Qt.locale(), Locale.ShortFormat) : ""
                            font.pixelSize: 10
                            color: Glass.GlassTokens.textMuted
                        }

                        Flow {
                            visible: Boolean(notifCard.actNames && notifCard.actNames.length > 0)
                            Layout.fillWidth: true
                            Layout.topMargin: 2
                            spacing: 6

                            Repeater {
                                model: notifCard.actNames ? notifCard.actNames.length : 0

                                Rectangle {
                                    required property int index
                                    readonly property string actionId: String(notifCard.actNames[index] || "")
                                    readonly property string actionLabel: (notifCard.actLabels && index < notifCard.actLabels.length)
                                        ? String(notifCard.actLabels[index] || actionId)
                                        : actionId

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

            // --- Widgets Stack ---
            ColumnLayout {
                visible: contentRoot.hasAnyWidget
                Layout.fillWidth: true
                Layout.topMargin: 2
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
                    nowDate: contentRoot.nowDate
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
                    nowDate: contentRoot.nowDate
                    glassIntensity: contentRoot.glassIntensity
                    tintMode: contentRoot.tintMode
                }
            }
        }
    }
}
