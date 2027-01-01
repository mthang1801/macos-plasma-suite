import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import "shared" as Glass
import "VietnameseLunar.js" as VietnameseLunar

Glass.GlassSurface {
    id: calCard

    property bool weekStartsMonday: true
    property bool showLunarCalendar: true
    readonly property bool lunarActive: showLunarCalendar && visible
    property int glassIntensity: 1
    property var nowDate: new Date()

    property int viewYear: nowDate.getFullYear()
    property int viewMonth: nowDate.getMonth()
    property int selectedYear: nowDate.getFullYear()
    property int selectedMonth: nowDate.getMonth()
    property int selectedDay: nowDate.getDate()

    readonly property int todayYear: nowDate.getFullYear()
    readonly property int todayMonth: nowDate.getMonth()
    readonly property int todayDay: nowDate.getDate()
    readonly property bool isViewingCurrentMonth: viewYear === todayYear && viewMonth === todayMonth

    readonly property var weekdayLabels: weekStartsMonday
        ? ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"]
        : ["Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"]

    readonly property string monthYearTitle: {
        const dt = new Date(viewYear, viewMonth, 1, 12, 0, 0);
        try {
            return dt.toLocaleDateString(Qt.locale(), "MMMM yyyy");
        } catch (e) {
            const months = [
                "January", "February", "March", "April", "May", "June",
                "July", "August", "September", "October", "November", "December"
            ];
            return months[viewMonth] + " " + viewYear;
        }
    }

    readonly property var cells: buildCalendarCells(viewYear, viewMonth, weekStartsMonday, lunarActive)

    function buildCalendarCells(year, month, mondayFirst, computeLunar) {
        const firstDay = new Date(Date.UTC(year, month, 1));
        const rawDow = firstDay.getUTCDay(); // 0=Sun..6=Sat
        const leading = mondayFirst ? ((rawDow + 6) % 7) : rawDow;
        const list = [];
        for (let i = 0; i < 42; ++i) {
            const d = new Date(Date.UTC(year, month, 1 - leading + i));
            const cy = d.getUTCFullYear();
            const cm = d.getUTCMonth();
            const cd = d.getUTCDate();
            list.push({
                year: cy,
                month: cm,
                day: cd,
                inMonth: cy === year && cm === month,
                lunar: computeLunar ? VietnameseLunar.solarToLunar(cy, cm + 1, cd) : null
            });
        }
        return list;
    }

    function stepMonth(delta) {
        const next = new Date(Date.UTC(viewYear, viewMonth + delta, 1));
        viewYear = next.getUTCFullYear();
        viewMonth = next.getUTCMonth();
    }

    function resetToToday() {
        viewYear = todayYear;
        viewMonth = todayMonth;
        selectedYear = todayYear;
        selectedMonth = todayMonth;
        selectedDay = todayDay;
    }

    intensity: glassIntensity
    fillOpacity: Glass.GlassTokens.isDark ? 0.24 : 0.34
    radius: 18
    enablePointerSheen: false

    implicitHeight: Math.round(innerCol.implicitHeight + (calCard.showLunarCalendar ? 20 : 18))

    ColumnLayout {
        id: innerCol
        anchors.fill: parent
        anchors.margins: 10
        spacing: 6

        RowLayout {
            Layout.fillWidth: true
            spacing: 6

            Label {
                Layout.fillWidth: true
                text: calCard.monthYearTitle
                font.pixelSize: 13
                font.weight: Font.DemiBold
                color: Glass.GlassTokens.textPrimary
                elide: Text.ElideRight
            }

            Rectangle {
                visible: !calCard.isViewingCurrentMonth
                implicitWidth: Math.round(todayLbl.implicitWidth + 14)
                implicitHeight: 20
                radius: 10
                color: todayMouse.containsMouse
                    ? Glass.GlassTokens.pillActiveFill(calCard.glassIntensity)
                    : Glass.GlassTokens.pillHoverFill(calCard.glassIntensity)

                Label {
                    id: todayLbl
                    anchors.centerIn: parent
                    text: i18n("Today")
                    font.pixelSize: 10
                    font.weight: Font.DemiBold
                    color: Glass.GlassTokens.textPrimary
                }

                MouseArea {
                    id: todayMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: calCard.resetToToday()
                }
            }

            Rectangle {
                implicitWidth: 22
                implicitHeight: 22
                radius: 11
                color: prevMouse.containsMouse
                    ? Glass.GlassTokens.pillHoverFill(calCard.glassIntensity)
                    : "transparent"

                Label {
                    anchors.centerIn: parent
                    text: "‹"
                    font.pixelSize: 15
                    font.weight: Font.DemiBold
                    color: Glass.GlassTokens.textSecondary
                }

                MouseArea {
                    id: prevMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: calCard.stepMonth(-1)
                }
            }

            Rectangle {
                implicitWidth: 22
                implicitHeight: 22
                radius: 11
                color: nextMouse.containsMouse
                    ? Glass.GlassTokens.pillHoverFill(calCard.glassIntensity)
                    : "transparent"

                Label {
                    anchors.centerIn: parent
                    text: "›"
                    font.pixelSize: 15
                    font.weight: Font.DemiBold
                    color: Glass.GlassTokens.textSecondary
                }

                MouseArea {
                    id: nextMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: calCard.stepMonth(1)
                }
            }
        }

        Grid {
            Layout.fillWidth: true
            // A hidden calendar can have zero width while the drawer opens.
            readonly property int cellWidth: Math.max(1, Math.floor((width - 6 * columnSpacing) / 7))
            columns: 7
            rowSpacing: 3
            columnSpacing: 2

            Repeater {
                model: calCard.weekdayLabels

                Item {
                    width: parent.cellWidth
                    height: 18

                    Label {
                        anchors.centerIn: parent
                        text: modelData
                        font.pixelSize: 10
                        font.weight: Font.DemiBold
                        color: Glass.GlassTokens.textMuted
                    }
                }
            }

            Repeater {
                model: calCard.cells

                Item {
                    id: dayCell
                    required property var modelData
                    readonly property bool isToday: modelData.year === calCard.todayYear
                        && modelData.month === calCard.todayMonth
                        && modelData.day === calCard.todayDay
                    readonly property bool isSelected: modelData.year === calCard.selectedYear
                        && modelData.month === calCard.selectedMonth
                        && modelData.day === calCard.selectedDay
                    readonly property string lunarShortText: (calCard.showLunarCalendar && modelData.lunar)
                        ? VietnameseLunar.formatShort(modelData.lunar)
                        : ""
                    readonly property string lunarTooltipText: (!calCard.showLunarCalendar || !modelData.lunar)
                        ? ""
                        : (modelData.lunar.leap
                            ? i18n("Vietnamese lunar date: %1 (leap month)", VietnameseLunar.formatDate(modelData.lunar))
                            : i18n("Vietnamese lunar date: %1", VietnameseLunar.formatDate(modelData.lunar)))

                    width: parent.cellWidth
                    height: calCard.showLunarCalendar ? 34 : 21

                    Rectangle {
                        id: highlightRect
                        anchors.centerIn: parent
                        width: calCard.showLunarCalendar ? Math.min(parent.width, 38) : 20
                        height: calCard.showLunarCalendar ? (parent.height - 2) : 20
                        radius: calCard.showLunarCalendar ? 8 : 10
                        color: dayCell.isToday
                            ? "#FF453A"
                            : (dayCell.isSelected
                                ? Glass.GlassTokens.pillActiveFill(calCard.glassIntensity)
                                : (dayMouse.containsMouse
                                    ? Glass.GlassTokens.pillHoverFill(calCard.glassIntensity)
                                    : "transparent"))
                        border.width: (!dayCell.isToday && dayCell.isSelected) ? 1 : 0
                        border.color: Glass.GlassTokens.specularTopColor(calCard.glassIntensity)
                    }

                    Column {
                        anchors.centerIn: parent
                        width: calCard.showLunarCalendar ? Math.max(1, highlightRect.width - 2) : parent.width
                        spacing: 0

                        Label {
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            topPadding: 0
                            bottomPadding: 0
                            text: String(dayCell.modelData.day)
                            font.pixelSize: 11
                            font.weight: (dayCell.isToday || dayCell.isSelected) ? Font.DemiBold : Font.Normal
                            color: dayCell.isToday
                                ? "#FFFFFF"
                                : Glass.GlassTokens.textPrimary
                            opacity: dayCell.isToday ? 1.0 : (dayCell.modelData.inMonth ? 0.94 : 0.36)
                        }

                        Label {
                            visible: calCard.showLunarCalendar
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            topPadding: 0
                            bottomPadding: 0
                            maximumLineCount: 1
                            text: dayCell.lunarShortText
                            font.pixelSize: 9
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 7
                            color: dayCell.isToday
                                ? "#FFFFFF"
                                : Glass.GlassTokens.textSecondary
                            opacity: dayCell.isToday
                                ? 0.90
                                : (dayCell.isSelected
                                    ? 0.96
                                    : (dayCell.modelData.inMonth ? 0.78 : 0.34))
                        }
                    }

                    MouseArea {
                        id: dayMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        ToolTip.visible: dayMouse.containsMouse && dayCell.lunarTooltipText.length > 0
                        ToolTip.delay: 400
                        ToolTip.text: dayCell.lunarTooltipText
                        onClicked: {
                            calCard.selectedYear = dayCell.modelData.year;
                            calCard.selectedMonth = dayCell.modelData.month;
                            calCard.selectedDay = dayCell.modelData.day;
                            if (!dayCell.modelData.inMonth) {
                                calCard.viewYear = dayCell.modelData.year;
                                calCard.viewMonth = dayCell.modelData.month;
                            }
                        }
                    }
                }
            }
        }
    }
}
