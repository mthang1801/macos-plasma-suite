import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import Qt.labs.qmlmodels
import "shared" as Glass
import "MessageLinks.js" as MessageLinks

ColumnLayout {
    id: contentRoot

    required property var notifCtrl
    property var nowDate: new Date()
    property bool use24Hour: false
    property bool showCalendarWidget: true
    property bool weekStartsMonday: true
    property bool showLunarCalendar: true
    property bool showWeatherWidget: true
    property bool showDevicesWidget: true
    property bool showWorldClocksWidget: true
    property string worldClockZones: "Ho Chi Minh=Asia/Ho_Chi_Minh,Tokyo=Asia/Tokyo,London=Europe/London,New York=America/New_York"
    property int glassIntensity: 1
    property int tintMode: 0
    property bool panelOpen: false

    readonly property string emptyKey: "empty"

    // The list is the stored history: only then is anything loaded, pinned or counted.
    readonly property bool usesHistory: notifCtrl ? notifCtrl.usesHistory === true : false
    readonly property bool loading: notifCtrl ? notifCtrl.loading === true : false
    readonly property int newCount: usesHistory ? notifCtrl.newCount || 0 : 0
    readonly property string undoText: notifCtrl ? String(notifCtrl.undoText || "") : ""

    // nowDate, as far as it is shown: it stands still while the panel is closed.
    property var shownDate: new Date()

    signal closeRequested()

    // Opens the address a button names; never through a command line. The tests put theirs here.
    property var openUrl: function(url) { Qt.openUrlExternally(url); }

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
        if (diffSec < 60) return i18n("now");
        const diffMin = Math.floor(diffSec / 60);
        if (diffMin < 60) return i18n("%1m ago", diffMin);
        const diffHr = Math.floor(diffMin / 60);
        if (diffHr < 24) return i18n("%1h ago", diffHr);
        return String(dt.getHours()).padStart(2, "0") + ":" + String(dt.getMinutes()).padStart(2, "0");
    }

    spacing: 12

    // For the tooltips, whose Label is the style's: it takes a "<" or "&lt;" for markup, and the
    // desktop style drops "&word ". The characters put in are of no width.
    function asWritten(text) {
        return String(text).replace(/</g, "<\u200b").replace(/&/g, "&\ufeff");
    }

    component Pill: AbstractButton {
        id: pill

        property int intensity: 1
        property color fill: Glass.GlassTokens.pillHoverFill(intensity)

        // Of a card's button: the message as it is worded, and where the button leads. chosen() is
        // a click on what was there when its press began.
        property int wording: 0
        property string leadsTo: ""
        property string began: ""
        signal chosen()

        implicitWidth: Math.round(pillLbl.implicitWidth + 16)
        implicitHeight: 22
        hoverEnabled: true
        // A click must not take the keyboard from the drawer.
        focusPolicy: Qt.TabFocus
        Keys.onReturnPressed: { began = ""; clicked(); }
        Keys.onEnterPressed: { began = ""; clicked(); }
        onPressed: began = wording + " " + leadsTo
        onCanceled: began = ""
        // Not every click has a press before it: Return, a screen reader.
        onClicked: {
            const was = began;
            began = "";
            if (was === "" || was === wording + " " + leadsTo) {
                chosen();
            }
        }

        background: Rectangle {
            radius: height / 2
            color: pill.fill
            border.width: pill.visualFocus ? 2 : 1
            border.color: pill.visualFocus ? Glass.GlassTokens.accentColor
                : Glass.GlassTokens.outerBorderColor(pill.intensity)

            Rectangle {
                anchors.fill: parent
                radius: parent.radius
                visible: pill.hovered || pill.down
                color: Glass.GlassTokens.pillActiveFill(pill.intensity)
            }
        }

        contentItem: Label {
            id: pillLbl
            text: pill.text
            font.pixelSize: 11
            font.weight: Font.Medium
            color: Glass.GlassTokens.textPrimary
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }

        HoverHandler {
            cursorShape: Qt.PointingHandCursor
        }
    }

    // Like Pill, for what has no button of its own.
    component Aimed: MouseArea {
        property int wording: 0
        property string leadsTo: ""
        property string began: ""
        signal chosen()

        onPressed: began = wording + " " + leadsTo
        onClicked: {
            if (began === wording + " " + leadsTo) {
                chosen();
            }
        }
    }

    // "Open link · host". Of a long host the end stays: that is the part that counts.
    component LinkPill: Pill {
        id: linkPill

        property string host: ""

        text: i18n("Open link · %1", host)
        implicitWidth: Math.ceil(linkWords.implicitWidth) + Math.ceil(linkHost.implicitWidth) + 16
        leftPadding: 8
        rightPadding: 8

        contentItem: RowLayout {
            spacing: 0

            Label {
                id: linkWords
                text: i18n("Open link") + " · "
                font.pixelSize: 11
                font.weight: Font.Medium
                color: Glass.GlassTokens.textPrimary
            }

            Label {
                id: linkHost
                objectName: "linkHost"
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                text: linkPill.host
                textFormat: Text.PlainText
                font.pixelSize: 11
                font.weight: Font.Medium
                color: Glass.GlassTokens.textPrimary
                elide: Text.ElideLeft
            }
        }
    }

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
            scrollView.noteNewer(contentRoot.usesHistory ? contentRoot.notifCtrl.newer || 0 : 0);
            // Also after a sync that changes nothing.
            Qt.callLater(scrollView.lookAround);
            // Until the first answer it is not known that there is nothing.
            return list.length > 0 || contentRoot.loading ? list : [{ key: contentRoot.emptyKey }];
        }
        onBeforeSync: {
            scrollView.syncing = true;
            scrollView.savePlace();
        }
        onAfterSync: {
            scrollView.restorePlace();
            scrollView.syncing = false;
        }
    }

    Connections {
        target: contentRoot.notifCtrl
        // A controller without the history has none of the last three.
        ignoreUnknownSignals: true

        function onRowsChanged() {
            // What has failed is not asked for again because something else has arrived.
            scrollView.asked = Object.assign({}, scrollView.failed);
            notificationRows.schedule();
        }
        function onRowsReady() { scrollView.showAnswer(); }
        function onFailed() {
            scrollView.failed = Object.assign({}, scrollView.asked);
        }
        // Another request can fail while the click still waits for its own.
        function onClickFailed(newest) {
            if (newest) {
                scrollView.toTop = false;
            } else {
                scrollView.hold = null;
            }
        }
    }

    onPanelOpenChanged: {
        scrollView.reset();
        if (panelOpen) {
            scrollView.positionViewAtBeginning();
        }
    }

    onUsesHistoryChanged: scrollView.reset()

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
    Item {
        Layout.fillWidth: true
        Layout.fillHeight: true

        ListView {
            id: scrollView
            anchors.fill: parent
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            spacing: 10
            cacheBuffer: 160
            // A change of the list would build every card on screen anew. Off while closed, which
            // gives the pool back.
            reuseItems: contentRoot.panelOpen
            currentIndex: -1
            model: notificationRows.rows

            // Some styles keep an unneeded scroll bar "visible", so its size decides.
            readonly property bool scrollable: vScroll.visible && vScroll.size < 1
            readonly property real cardWidth: Math.max(200, width - (scrollable ? Math.ceil(vScroll.width + 6) : 2))

            // The first card on screen before the list changed, its place, and the keys from there on;
            // null at the beginning and while closed.
            property var place: null
            property bool syncing: false

            // Messages of the open group above the held ones, as of the rows that show and as last read.
            property int newerShown: 0
            property int newerRead: 0

            // A clicked header, held in place until what was clicked is shown: { key, atTop, opening }.
            property var hold: null
            // Inside the call of a click on a header.
            property bool clicking: false
            // "↑ N new" was clicked: the answer to it is shown at the very beginning.
            property bool toTop: false

            // What was asked for at each edge, so that one edge asks once.
            property var asked: ({})
            // The edges that were asked when a request failed: they wait until the view leaves them
            // or the user does something, so a failing agent is not asked again at every refresh.
            property var failed: ({})
            // The open group, while its header is scrolled out: { key, name, icon, count }.
            property var pinned: null

            function noteNewer(newer) {
                newerShown = newerRead;
                newerRead = newer;
            }

            function forgetClick() {
                hold = null;
                toTop = false;
            }

            // Another opening, or the other list.
            function reset() {
                forgetClick();
                asked = ({});
                failed = ({});
                pinned = null;
                newerShown = 0;
                newerRead = 0;
                Qt.callLater(lookAround);
            }

            // A click on a header, or with `atTop` on the pinned one. Its place is noted before the
            // controller is told, which may answer inside the call.
            function clickHeader(key, atTop) {
                const ctrl = contentRoot.notifCtrl;
                const rows = notificationRows;
                forgetClick();
                if (contentRoot.usesHistory) {
                    hold = { key: key, atTop: atTop, opening: key !== String(ctrl.openGroup || "") };
                }
                clicking = true;
                ctrl.toggleGroup(key);
                clicking = false;
                rows.sync();
            }

            // The answer to something the user did.
            function showAnswer() {
                asked = ({});
                failed = ({});
                if (!contentRoot.panelOpen) {
                    return;
                }
                if (toTop && contentRoot.newCount === 0) {
                    toTop = false;
                    // Before the rows change: no place is held, and the cards being prepared around the
                    // old one are dropped while their rows still exist.
                    positionViewAtBeginning();
                    newerRead = 0;
                }
                notificationRows.sync();
                // Only a group that has to be fetched is answered later, and a page that was on its way may
                // come first. Anything else is answered inside the click: a group closed, a click taken back.
                if (hold && (clicking || !hold.opening || String(contentRoot.notifCtrl.openGroup || "") === hold.key
                        || notificationRows.indexOf(hold.key) < 0)) {
                    hold = null;
                }
            }

            // The rows of the open group's held messages; null when there are none.
            function openSpan() {
                const rows = notificationRows.shown;
                const head = rows.findIndex(function(row) { return row.isGroup && row.groupExpanded; });
                if (head < 0) {
                    return null;
                }
                let to = head;
                while (to + 1 < rows.length && rows[to + 1].isInGroup && !rows[to + 1].isGroup) {
                    ++to;
                }
                return to > head ? { head: head, from: head + 1, to: to } : null;
            }

            // The first and last row on screen; null when there is none.
            function visibleRows() {
                let first = -1;
                let last = -1;
                for (const item of contentItem.children) {
                    if (item.rowIndex === undefined || item.rowIndex < 0 || !item.visible
                            || item.y + item.height <= contentY || item.y >= contentY + height) {
                        continue;
                    }
                    first = first < 0 ? item.rowIndex : Math.min(first, item.rowIndex);
                    last = Math.max(last, item.rowIndex);
                }
                return first < 0 ? null : { first: first, last: last };
            }

            // The rows on screen: a page that comes late must not push them out.
            function keysOnScreen() {
                const view = visibleRows();
                return view ? notificationRows.shown.slice(view.first, view.last + 1).map(function(row) {
                    return row.key;
                }) : [];
            }

            // `key` names the edge that is near, "" when it is not.
            function edge(name, key, load) {
                if (asked[name] !== key) {
                    asked[name] = key;
                    if (key !== "") {
                        contentRoot.notifCtrl[load]();
                    }
                }
            }

            // After the view has moved and after a sync, once per turn of the event loop.
            function lookAround() {
                const ctrl = contentRoot.notifCtrl;
                if (!contentRoot.panelOpen || !ctrl) {
                    return;
                }
                if (ctrl.viewAtTop !== undefined) {
                    ctrl.viewAtTop = atYBeginning;
                }
                if (ctrl.reader !== undefined) {
                    ctrl.reader = scrollView;
                }
                const rows = notificationRows.shown;
                if (!contentRoot.usesHistory || rows.length === 0 || height <= 0) {
                    pinned = null;
                    return;
                }
                const view = visibleRows();
                const span = openSpan();
                // Whether a message of the open group is on screen.
                const reading = span !== null && view !== null && view.last >= span.from && view.first <= span.to;
                edge("older", reading && ctrl.older > 0 && view.last >= span.to - 20 ? rows[span.to].key : "",
                    "loadOlder");
                edge("newer", reading && ctrl.newer > 0 && view.first <= span.from + 20 ? rows[span.from].key : "",
                    "loadNewer");

                let lastGroup = rows.length - 1;
                while (lastGroup > 0 && rows[lastGroup].isInGroup) {
                    --lastGroup;
                }
                const atEnd = footerItem !== null && footerItem.y < contentY + height;
                edge("groups", rows[0].key !== contentRoot.emptyKey && (atEnd || view !== null && view.last >= lastGroup - 20)
                    ? rows[rows.length - 1].key : "", "loadMoreGroups");

                const header = reading ? itemAtIndex(span.head) : null;
                if (!reading || header && header.y >= contentY - 0.5) {
                    pinned = null;
                    return;
                }
                const group = rows[span.head];
                if (!pinned || pinned.key !== group.key || pinned.name !== group.appName
                        || pinned.icon !== group.iconName || pinned.count !== group.groupCount) {
                    pinned = { key: group.key, name: group.appName, icon: group.iconName, count: group.groupCount };
                }
            }

            onContentYChanged: Qt.callLater(lookAround)
            onHeightChanged: Qt.callLater(lookAround)
            // At once: the history asks this when an answer comes, to know whether the list may move.
            onAtYBeginningChanged: {
                if (!syncing && contentRoot.panelOpen && contentRoot.notifCtrl && contentRoot.notifCtrl.viewAtTop !== undefined) {
                    contentRoot.notifCtrl.viewAtTop = atYBeginning;
                }
            }

            // ListView holds still the first card it has built, which can be above the view, and moves
            // its origin when rows change there. So note what is on screen and put it back afterwards.
            function savePlace() {
                place = null;
                // Without rows the panel is just opening, and starts at the top.
                if (count === 0 || !contentRoot.panelOpen) {
                    return;
                }
                const offset = contentY - originY;
                const held = hold ? notificationRows.indexOf(hold.key) : -1;
                const header = held >= 0 ? itemAtIndex(held) : null;
                // A header that is pinned is far above: it goes to the top.
                if (held >= 0 && (header || hold.atTop)) {
                    place = { y: hold.atTop ? 0 : header.y - contentY, offset: offset, keys: [hold.key] };
                    return;
                }
                // With newer messages still to come, the beginning is not the newest: hold the message being
                // read, as they come in between it and what is above.
                if (atYBeginning && newerShown === 0) {
                    return;
                }
                const span = newerShown > 0 ? openSpan() : null;
                const view = span ? visibleRows() : null;
                const from = view && view.last >= span.from && view.first <= span.to ? span.from : 0;
                for (let i = from; i < count; ++i) {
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
                // Read first: everything that moves the view here stops a running flick.
                const velocity = flicking ? verticalVelocity : 0;
                putBack();
                if (velocity !== 0 && !flicking && place) {
                    flick(0, -velocity);
                }
            }

            function putBack() {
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
                                        scrollView.forgetClick();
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

                        ListView.onPooled: visible = false
                        ListView.onReused: {
                            visible = true;
                            settleHeight();
                        }
                    }
                }

                DelegateChoice {
                    // The wrapper indents the cards of a group.
                    Item {
                        id: slot
                        required property var model
                        required property int index
                        readonly property int rowIndex: index

                        width: scrollView.cardWidth
                        height: notifCard.implicitHeight

                        function settleHeight() {
                            cardCol.ensurePolished();
                            // The buttons wrap only once the Flow has its width, and change the height again.
                            actionFlow.forceLayout();
                            linkFlow.forceLayout();
                            cardCol.ensurePolished();
                        }

                        // ListView places a new card by its height now; wrapped text would make it grow later,
                        // and the view would jump while scrolling up.
                        Component.onCompleted: settleHeight()
                        // A card in the pool stays a child of the list, shown to its own code, with its
                        // old place and whatever press or hover it had. Hidden, it has none of them.
                        // A hidden button keeps `focus`, in a window that is not active too, and Return
                        // would open the next message's link: nothing in the card keeps it.
                        function dropFocus(item) {
                            let had = false;
                            for (let i = 0; i < item.children.length; ++i) {
                                const child = item.children[i];
                                had = dropFocus(child) || had || child.focus;
                                child.focus = false;
                            }
                            return had;
                        }
                        // The keyboard stays in the panel.
                        function keepKeyboard(had) {
                            if (had && scrollView.focus) {
                                contentRoot.forceActiveFocus();
                            }
                        }
                        // A button that leads elsewhere now gives the keyboard up: Return would open
                        // what was never read.
                        function leave(button) {
                            const had = button.focus;
                            button.focus = false;
                            keepKeyboard(had);
                        }
                        ListView.onPooled: {
                            keepKeyboard(dropFocus(slot));
                            visible = false;
                        }
                        ListView.onReused: {
                            visible = true;
                            settleHeight();
                        }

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
                            readonly property var links: JSON.parse(model.linksJson || "[]")
                            // Only when unfolded, so that a long list does not grow.
                            readonly property var web: isIPhone && detailsExpanded
                                ? MessageLinks.webVersion(appName) : null

                            // Goes up when the message says something else.
                            property int wording: 0
                            onRowKeyChanged: ++wording
                            onAppNameChanged: ++wording
                            onSummaryTextChanged: ++wording
                            onBodyTextChanged: ++wording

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
                                scrollView.forgetClick();
                                const content = contentRoot;
                                const ctrl = content.notifCtrl;
                                const opensItem = actionId === null || actionId === openAction;
                                if (ctrl && ctrl.invokeAction(rowKey, actionId, content.Window.window, model.mark)
                                        && opensItem) {
                                    content.closeRequested();
                                }
                            }

                            // Closing destroys this card: nothing is read from it afterwards.
                            function open(url) {
                                scrollView.forgetClick();
                                const content = contentRoot;
                                content.openUrl(url);
                                content.closeRequested();
                            }

                            function activate() {
                                const content = contentRoot;
                                if (isGroupRow) {
                                    scrollView.clickHeader(rowKey, false);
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

                            Aimed {
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: (notifCard.isGroupRow || notifCard.isIPhone || notifCard.canInvokeDefault
                                    || notifCard.openAction || notifCard.canFocusApp)
                                    ? Qt.PointingHandCursor : Qt.ArrowCursor
                                // To fold or unfold does nothing to a message: a new one does not matter.
                                readonly property bool folds: notifCard.isGroupRow || notifCard.isIPhone
                                wording: folds ? 0 : notifCard.wording
                                leadsTo: folds ? "fold " + notifCard.rowKey
                                    : notifCard.canInvokeDefault ? "default" : notifCard.openAction
                                    || (notifCard.canFocusApp ? "focus " + notifCard.desktopEntry : "")
                                onChosen: notifCard.activate()
                                ToolTip.visible: containsMouse && notifCard.canFocusApp
                                ToolTip.delay: 600
                                ToolTip.text: contentRoot.asWritten(i18n("Switch to %1", notifCard.appName))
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
                                        textFormat: Text.PlainText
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

                                    AbstractButton {
                                        id: detailsButton
                                        objectName: "detailsButton"
                                        visible: notifCard.isGroupRow || notifCard.isIPhone
                                        implicitWidth: Math.round(grpLbl.implicitWidth + 12)
                                        implicitHeight: 18
                                        // A click must not take the keyboard from the drawer.
                                        focusPolicy: Qt.TabFocus
                                        text: {
                                            if (notifCard.isGroupRow) {
                                                return notifCard.groupExpanded ? i18n("Collapse") : i18n("Expand (%1)", notifCard.groupCount);
                                            }
                                            return notifCard.detailsExpanded ? i18n("Show less") : i18n("Details");
                                        }
                                        Accessible.role: Accessible.Button
                                        Accessible.name: text
                                        Accessible.checkable: true
                                        Accessible.checked: notifCard.isGroupRow ? notifCard.groupExpanded
                                            : notifCard.detailsExpanded
                                        Keys.onReturnPressed: clicked()
                                        Keys.onEnterPressed: clicked()
                                        onClicked: notifCard.activate()

                                        HoverHandler { cursorShape: Qt.PointingHandCursor }

                                        background: Rectangle {
                                            radius: 9
                                            color: Glass.GlassTokens.pillHoverFill(contentRoot.glassIntensity)
                                            border.width: detailsButton.visualFocus ? 2 : 0
                                            border.color: Glass.GlassTokens.accentColor
                                        }

                                        contentItem: Label {
                                            id: grpLbl
                                            text: detailsButton.text
                                            textFormat: Text.PlainText
                                            horizontalAlignment: Text.AlignHCenter
                                            verticalAlignment: Text.AlignVCenter
                                            font.pixelSize: 10
                                            font.weight: Font.Medium
                                            color: Glass.GlassTokens.textSecondary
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

                                        Aimed {
                                            id: closeBtnMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            // That of a group is meant for the group, whatever its newest is.
                                            wording: notifCard.isGroupRow ? 0 : notifCard.wording
                                            leadsTo: notifCard.rowKey
                                            onChosen: {
                                                if (contentRoot.notifCtrl) {
                                                    scrollView.forgetClick();
                                                    contentRoot.notifCtrl.closeRow(notifCard.rowKey, model.mark);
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
                                    id: linkFlow
                                    visible: notifCard.links.length > 0 || notifCard.web !== null
                                    Layout.fillWidth: true
                                    Layout.topMargin: 2
                                    spacing: 6

                                    Repeater {
                                        model: notifCard.links.length

                                        LinkPill {
                                            required property int index
                                            readonly property var link: notifCard.links[index] ?? ({ url: "", host: "" })

                                            objectName: "linkButton"
                                            host: link.host
                                            width: Math.min(implicitWidth, linkFlow.width)
                                            intensity: contentRoot.glassIntensity
                                            wording: notifCard.wording
                                            leadsTo: link.url
                                            onLeadsToChanged: slot.leave(this)
                                            onChosen: notifCard.open(link.url)
                                        }
                                    }

                                    Pill {
                                        objectName: "webButton"
                                        visible: notifCard.web !== null
                                        text: notifCard.web ? i18n("Open %1", notifCard.web.name) : ""
                                        intensity: contentRoot.glassIntensity
                                        wording: notifCard.wording
                                        leadsTo: notifCard.web ? notifCard.web.url : ""
                                        onLeadsToChanged: slot.leave(this)
                                        onChosen: notifCard.open(notifCard.web.url)
                                    }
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
                                                textFormat: Text.PlainText
                                                font.pixelSize: 11
                                                font.weight: Font.Medium
                                                color: Glass.GlassTokens.textPrimary
                                            }

                                            Aimed {
                                                id: actMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                wording: notifCard.wording
                                                leadsTo: JSON.stringify([parent.actionId, parent.actionLabel])
                                                onChosen: notifCard.invoke(parent.actionId)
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
                        showLunarCalendar: contentRoot.showLunarCalendar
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

        // The header of the open group, once it is scrolled out.
        AbstractButton {
            id: pinnedHeader
            objectName: "pinnedHeader"

            readonly property var group: scrollView.pinned

            visible: group !== null
            width: scrollView.cardWidth
            implicitHeight: 38
            leftPadding: 10
            rightPadding: 10
            hoverEnabled: true
            focusPolicy: Qt.TabFocus
            text: i18n("Collapse")
            Accessible.name: i18n("Collapse %1", group ? group.name : "")
            Keys.onReturnPressed: clicked()
            Keys.onEnterPressed: clicked()
            // What hides it must not take the keyboard along.
            onVisibleChanged: if (!visible && activeFocus) contentRoot.forceActiveFocus()

            onClicked: scrollView.clickHeader(group.key, true)

            // Cards pass under it, so nothing may show through: the theme's window colour under the
            // glass, whose fill is translucent with some tints.
            background: Rectangle {
                radius: 16
                color: Glass.GlassTokens.palette.window

                Glass.GlassSurface {
                    anchors.fill: parent
                    intensity: contentRoot.glassIntensity
                    tintMode: contentRoot.tintMode
                    fillOpacity: 0.96
                    radius: 16
                    enablePointerSheen: false
                }

                Rectangle {
                    anchors.fill: parent
                    radius: 16
                    color: "transparent"
                    visible: pinnedHeader.visualFocus
                    border.width: 2
                    border.color: Glass.GlassTokens.accentColor
                }
            }

            contentItem: RowLayout {
                spacing: 7

                Kirigami.Icon {
                    Layout.preferredWidth: 16
                    Layout.preferredHeight: 16
                    source: pinnedHeader.group ? pinnedHeader.group.icon : ""
                }

                Label {
                    Layout.fillWidth: true
                    text: pinnedHeader.group ? pinnedHeader.group.name : ""
                    textFormat: Text.PlainText
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    color: Glass.GlassTokens.textSecondary
                    elide: Text.ElideRight
                }

                Label {
                    text: pinnedHeader.group ? String(pinnedHeader.group.count) : ""
                    font.pixelSize: 10
                    color: Glass.GlassTokens.textMuted
                }

                Rectangle {
                    implicitWidth: Math.round(collapseLbl.implicitWidth + 12)
                    implicitHeight: 18
                    radius: 9
                    color: pinnedHeader.hovered ? Glass.GlassTokens.pillActiveFill(contentRoot.glassIntensity)
                        : Glass.GlassTokens.pillHoverFill(contentRoot.glassIntensity)

                    Label {
                        id: collapseLbl
                        anchors.centerIn: parent
                        text: pinnedHeader.text
                        font.pixelSize: 10
                        font.weight: Font.Medium
                        color: Glass.GlassTokens.textSecondary
                    }
                }
            }

            HoverHandler {
                cursorShape: Qt.PointingHandCursor
            }
        }

        Pill {
            objectName: "newButton"
            visible: contentRoot.newCount > 0
            x: Math.round((scrollView.cardWidth - width) / 2)
            y: pinnedHeader.visible ? pinnedHeader.height + 6 : 6
            intensity: contentRoot.glassIntensity
            // Over cards: nothing may show through, so the window colour under the glass tint.
            fill: Qt.tint(Glass.GlassTokens.palette.window,
                Glass.GlassTokens.surfaceFill(contentRoot.glassIntensity, 0.96, contentRoot.tintMode))
            text: i18n("↑ %1 new", contentRoot.newCount)
            Accessible.name: i18np("%1 new notification", "%1 new notifications", contentRoot.newCount)
            onVisibleChanged: if (!visible && activeFocus) contentRoot.forceActiveFocus()

            onClicked: {
                scrollView.forgetClick();
                scrollView.toTop = true;
                contentRoot.notifCtrl.toNewest();
            }
        }

        // Opaque under the glass, as the pinned header: cards can be below it.
        Rectangle {
            objectName: "undoBar"
            visible: contentRoot.undoText !== ""
            width: scrollView.cardWidth
            height: 36
            y: parent.height - height - 6
            radius: 16
            color: Glass.GlassTokens.palette.window

            Glass.GlassSurface {
                anchors.fill: parent
                intensity: contentRoot.glassIntensity
                tintMode: contentRoot.tintMode
                fillOpacity: 0.96
                radius: 16
                enablePointerSheen: false
            }

            // Clicks stay off the card underneath.
            MouseArea {
                anchors.fill: parent
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 12
                anchors.rightMargin: 8
                spacing: 8

                Label {
                    Layout.fillWidth: true
                    text: contentRoot.undoText
                    textFormat: Text.PlainText
                    font.pixelSize: 11
                    color: Glass.GlassTokens.textPrimary
                    elide: Text.ElideRight
                }

                Pill {
                    objectName: "undoButton"
                    intensity: contentRoot.glassIntensity
                    text: i18n("Undo")
                    Accessible.name: text
                    onVisibleChanged: if (!visible && activeFocus) contentRoot.forceActiveFocus()

                    onClicked: {
                        scrollView.forgetClick();
                        contentRoot.notifCtrl.undo();
                    }
                }
            }
        }
    }
}
