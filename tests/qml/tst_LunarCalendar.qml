import QtQuick
import QtQuick.Controls
import QtTest

// Rendered behavior tests for Vietnamese lunar dates across CalendarWidgetCard,
// NotificationCenterContent, NotificationCenterDrawer, and configGeneral.
TestCase {
    id: testCase
    name: "LunarCalendar"
    when: windowShown
    visible: true
    width: 400
    height: 760

    property var fake: null

    function i18n(text, a) {
        let out = String(text);
        if (a !== undefined) {
            out = out.replace("%1", String(a));
        }
        return out;
    }

    function i18np(singular, plural, count) {
        return String(count === 1 ? singular : plural).replace("%1", String(count));
    }

    Component {
        id: fakeControllerComponent

        QtObject {
            property bool usesHistory: false
            property bool loading: false
            property int newCount: 0
            property string undoText: ""
            property int notifCount: 0
            property bool dndActive: false
            property var weatherData: ({})
            property bool hasBattery: false
            property int batteryPercent: 0
            property bool batteryPluggedIn: false
            property var btDevices: []
            property var kdeConnectDevices: []
            property var worldClockOffsets: ({})
            property list<QtObject> notificationsModel
            property int drawerOpenedCount: 0

            signal rowsChanged()

            function readRows() {
                return [];
            }

            function onDrawerOpened() {
                drawerOpenedCount += 1;
            }
        }
    }

    Component {
        id: stubHistoryComponent

        QtObject {
            property bool ready: false
            property int retentionDays: 0
            function setRetentionDays(days, cb) {
                if (cb) cb(false);
            }
        }
    }

    function init() {
        fake = createTemporaryObject(fakeControllerComponent, testCase);
        verify(fake !== null, "fake controller was not created");
    }

    function cleanup() {
        fake = null;
    }

    // ---- tree inspection & UI helpers ----

    function settle() {
        waitForPolish(testCase.Window.window);
        wait(20);
    }

    function walk(node, visit, seen) {
        if (!node) return;
        const visited = seen || [];
        if (visited.indexOf(node) >= 0) return;
        visited.push(node);
        if (node.contentItem && node.contentItem !== node) {
            visit(node.contentItem);
            walk(node.contentItem, visit, visited);
        }
        if (node.children) {
            for (let i = 0; i < node.children.length; ++i) {
                const child = node.children[i];
                visit(child);
                walk(child, visit, visited);
            }
        }
    }

    function all(root, matches) {
        const found = [];
        walk(root, function(node) {
            if (matches(node)) {
                found.push(node);
            }
        });
        return found;
    }

    function isDayCell(item) {
        return item && item.modelData !== undefined && item.modelData !== null
            && item.modelData.day !== undefined
            && item.modelData.month !== undefined
            && item.modelData.year !== undefined
            && item.modelData.inMonth !== undefined;
    }

    function dayCells(card) {
        return all(card, isDayCell);
    }

    function findDayCell(card, y, m0, d) {
        const cells = dayCells(card);
        for (let i = 0; i < cells.length; ++i) {
            const md = cells[i].modelData;
            if (md.year === y && md.month === m0 && md.day === d) {
                return cells[i];
            }
        }
        return null;
    }

    function isTextItem(item) {
        return item && typeof item.text === "string"
            && item.paintedWidth !== undefined
            && item.font !== undefined;
    }

    function cellTextItems(cell, visibleOnly) {
        const items = all(cell, function(item) {
            return isTextItem(item) && (!visibleOnly || item.visible);
        });
        items.sort(function(a, b) {
            return a.mapToItem(cell, 0, 0).y - b.mapToItem(cell, 0, 0).y;
        });
        return items;
    }

    function cellGregorianLabel(cell) {
        const items = cellTextItems(cell, true);
        return items.length > 0 ? items[0] : null;
    }

    function cellLunarLabel(cell) {
        const items = cellTextItems(cell, true);
        return items.length > 1 ? items[1] : null;
    }

    function cellHighlightRect(cell) {
        const rects = all(cell, function(item) {
            return item && item.radius !== undefined && item.color !== undefined && item.border !== undefined;
        });
        return rects.length > 0 ? rects[0] : null;
    }

    function cellMouseArea(cell) {
        const areas = all(cell, function(item) {
            return item && item.containsMouse !== undefined && item.hoverEnabled !== undefined;
        });
        return areas.length > 0 ? areas[0] : null;
    }

    function findInnerColumn(card) {
        const matches = all(card, function(item) {
            if (!item || !item.children) return false;
            for (let i = 0; i < item.children.length; ++i) {
                if (item.children[i] && item.children[i].columns === 7) {
                    return true;
                }
            }
            return false;
        });
        return matches.length > 0 ? matches[0] : null;
    }

    function findCalendarCard(root) {
        const cards = all(root, function(item) {
            return item && item.weekStartsMonday !== undefined
                && item.viewYear !== undefined
                && item.viewMonth !== undefined
                && item.cells !== undefined
                && typeof item.stepMonth === "function";
        });
        return cards.length > 0 ? cards[0] : null;
    }

    function findNotificationContent(root) {
        const nodes = all(root, function(item) {
            return item && item.showCalendarWidget !== undefined
                && item.weekStartsMonday !== undefined
                && item.panelOpen !== undefined
                && item.notifCtrl !== undefined;
        });
        return nodes.length > 0 ? nodes[0] : null;
    }

    function createCard(props) {
        const comp = Qt.createComponent(Qt.resolvedUrl("plasmoids/notifications/contents/ui/CalendarWidgetCard.qml"));
        verify(comp.status === Component.Ready, "CalendarWidgetCard did not load: " + comp.errorString());
        const card = createTemporaryObject(comp, testCase, Object.assign({
            x: 16,
            y: 16,
            width: 320
        }, props || {}));
        verify(card !== null, "CalendarWidgetCard was not created");
        settle();
        return card;
    }

    function createContent(props) {
        const comp = Qt.createComponent(Qt.resolvedUrl("plasmoids/notifications/contents/ui/NotificationCenterContent.qml"));
        verify(comp.status === Component.Ready, "NotificationCenterContent did not load: " + comp.errorString());
        const content = createTemporaryObject(comp, testCase, Object.assign({
            notifCtrl: fake,
            panelOpen: true,
            width: 348,
            height: 700,
            use24Hour: true,
            showCalendarWidget: true,
            showWeatherWidget: false,
            showDevicesWidget: false,
            showWorldClocksWidget: false
        }, props || {}));
        verify(content !== null, "NotificationCenterContent was not created");
        settle();
        return content;
    }

    function createDrawer(props) {
        const comp = Qt.createComponent(Qt.resolvedUrl("plasmoids/notifications/contents/ui/NotificationCenterDrawer.qml"));
        verify(comp.status === Component.Ready, "NotificationCenterDrawer did not load: " + comp.errorString());
        const drawer = createTemporaryObject(comp, testCase, Object.assign({
            notifCtrl: fake,
            width: 420,
            height: 720,
            use24Hour: true,
            showCalendarWidget: true,
            showWeatherWidget: false,
            showDevicesWidget: false,
            showWorldClocksWidget: false
        }, props || {}));
        verify(drawer !== null, "NotificationCenterDrawer was not created");
        settle();
        return drawer;
    }

    function expectCellLunar(cell, expectedDay, expectedMonth, expectedYear, expectedLeap, expectedShort) {
        verify(cell !== null, "expected day cell to exist");
        verify(cell.modelData.lunar !== undefined && cell.modelData.lunar !== null,
            "cell " + cell.modelData.year + "-" + (cell.modelData.month + 1) + "-" + cell.modelData.day + " missing modelData.lunar");
        const l = cell.modelData.lunar;
        compare(l.day, expectedDay);
        compare(l.month, expectedMonth);
        compare(l.year, expectedYear);
        compare(l.leap, expectedLeap);
        const lbl = cellLunarLabel(cell);
        verify(lbl !== null, "expected visible lunar label in cell " + cell.modelData.day);
        compare(lbl.text, expectedShort);
    }

    // ---- Test 1: 42 cells under Monday-first & Sunday-first + adjacent spillover lunar dates ----

    function test_grid_42_cells_both_weekdays_and_spillover() {
        const card = createCard({
            nowDate: new Date(2025, 6, 15, 12, 0), // July 2025
            weekStartsMonday: true
        });
        // Baseline grid structure must be discoverable before lunar assertions.
        compare(card.cells.length, 42);
        compare(dayCells(card).length, 42);
        const jun30Mon = findDayCell(card, 2025, 5, 30);
        verify(jun30Mon !== null && jun30Mon.modelData.inMonth === false, "2025-06-30 must be leading spillover");

        verify(card.showLunarCalendar !== undefined, "CalendarWidgetCard must expose showLunarCalendar");
        compare(card.showLunarCalendar, true, "showLunarCalendar must default to true");

        // Monday-first: July 1, 2025 is Tuesday -> [0] is 2025-06-30, trailing includes 2025-08-01..2025-08-10.
        expectCellLunar(jun30Mon, 6, 6, 2025, false, "6");

        const aug01Mon = findDayCell(card, 2025, 7, 1);
        verify(aug01Mon !== null && aug01Mon.modelData.inMonth === false, "2025-08-01 must be trailing spillover");
        expectCellLunar(aug01Mon, 8, 6, 2025, true, "8N");

        const aug10Mon = findDayCell(card, 2025, 7, 10);
        verify(aug10Mon !== null && aug10Mon.modelData.inMonth === false, "2025-08-10 must be last spillover cell");
        expectCellLunar(aug10Mon, 17, 6, 2025, true, "17N");

        // Switch to Sunday-first: leading cells are 2025-06-29 and 2025-06-30; trailing ends on 2025-08-09.
        card.weekStartsMonday = false;
        settle();
        compare(card.cells.length, 42);
        compare(dayCells(card).length, 42);

        const jun29Sun = findDayCell(card, 2025, 5, 29);
        verify(jun29Sun !== null && jun29Sun.modelData.inMonth === false, "2025-06-29 must be leading spillover in Sunday-first");
        expectCellLunar(jun29Sun, 5, 6, 2025, false, "5");

        const jun30Sun = findDayCell(card, 2025, 5, 30);
        verify(jun30Sun !== null && jun30Sun.modelData.inMonth === false);
        expectCellLunar(jun30Sun, 6, 6, 2025, false, "6");

        const aug01Sun = findDayCell(card, 2025, 7, 1);
        verify(aug01Sun !== null && aug01Sun.modelData.inMonth === false);
        expectCellLunar(aug01Sun, 8, 6, 2025, true, "8N");

        const aug09Sun = findDayCell(card, 2025, 7, 9);
        verify(aug09Sun !== null && aug09Sun.modelData.inMonth === false);
        expectCellLunar(aug09Sun, 16, 6, 2025, true, "16N");
    }

    // ---- Test 2: Lunar day 1, normal days, leap month markers & public model fields ----

    function test_lunar_formatting_and_model_fields() {
        const card = createCard({
            nowDate: new Date(2025, 6, 25, 12, 0), // July 2025 (leap month 6 starts July 25)
            weekStartsMonday: true
        });
        verify(card.showLunarCalendar !== undefined, "CalendarWidgetCard must expose showLunarCalendar");
        compare(card.showLunarCalendar, true);

        expectCellLunar(findDayCell(card, 2025, 6, 24), 30, 6, 2025, false, "30");
        expectCellLunar(findDayCell(card, 2025, 6, 25), 1, 6, 2025, true, "1/6N");
        expectCellLunar(findDayCell(card, 2025, 6, 26), 2, 6, 2025, true, "2N");

        // Switch to February 2026: lunar year end (29/12/2025) -> Tet 2026 (1/1/2026).
        card.viewYear = 2026;
        card.viewMonth = 1;
        settle();

        expectCellLunar(findDayCell(card, 2026, 1, 16), 29, 12, 2025, false, "29");
        expectCellLunar(findDayCell(card, 2026, 1, 17), 1, 1, 2026, false, "1/1");
        expectCellLunar(findDayCell(card, 2026, 1, 18), 2, 1, 2026, false, "2");

        // Verify public lunar field contract and visual prominence across all 42 cells.
        const cells = dayCells(card);
        compare(cells.length, 42);
        for (let i = 0; i < cells.length; ++i) {
            const c = cells[i];
            const l = c.modelData.lunar;
            verify(l !== null && l !== undefined, "cell " + i + " missing modelData.lunar");
            verify(Number.isInteger(l.day) && l.day >= 1 && l.day <= 30, "invalid lunar day in cell " + i);
            verify(Number.isInteger(l.month) && l.month >= 1 && l.month <= 12, "lunar month must be 1..12 in cell " + i);
            verify(Number.isInteger(l.year), "invalid lunar year in cell " + i);
            compare(typeof l.leap, "boolean", "lunar leap must be boolean in cell " + i);

            const greg = cellGregorianLabel(c);
            const lun = cellLunarLabel(c);
            verify(greg !== null && lun !== null, "cell " + i + " must display Gregorian and lunar labels");
            compare(greg.text, String(c.modelData.day));
            verify(greg.font.pixelSize > lun.font.pixelSize,
                "Gregorian text (" + greg.font.pixelSize + ") must stay more prominent than lunar text (" + lun.font.pixelSize + ")");
        }
    }

    // ---- Test 3: Hover tooltips (non-leap and leap month) ----

    function test_hover_tooltips() {
        const card = createCard({
            nowDate: new Date(2025, 6, 15, 12, 0),
            weekStartsMonday: true
        });

        const normalCell = findDayCell(card, 2025, 6, 24); // 30/6/2025 non-leap
        const leapDayOneCell = findDayCell(card, 2025, 6, 25); // 1/6/2025 leap
        const leapDayTwoCell = findDayCell(card, 2025, 6, 26); // 2/6/2025 leap
        verify(normalCell !== null && leapDayOneCell !== null && leapDayTwoCell !== null);

        const maNormal = cellMouseArea(normalCell);
        const maLeap1 = cellMouseArea(leapDayOneCell);
        const maLeap2 = cellMouseArea(leapDayTwoCell);
        verify(maNormal !== null && maLeap1 !== null && maLeap2 !== null);

        compare(maNormal.ToolTip.text, "Vietnamese lunar date: 30/6/2025");
        compare(maLeap1.ToolTip.text, "Vietnamese lunar date: 1/6/2025 (leap month)");
        compare(maLeap2.ToolTip.text, "Vietnamese lunar date: 2/6/2025 (leap month)");

        // Hover normal cell and wait for tooltip delay.
        mouseMove(testCase, 2, 2);
        mouseMove(maNormal, maNormal.width / 2, maNormal.height / 2);
        tryCompare(maNormal, "containsMouse", true, 500);
        tryCompare(maNormal.ToolTip, "visible", true, 2000);

        // Hover leap cell and wait for tooltip delay.
        mouseMove(maLeap1, maLeap1.width / 2, maLeap1.height / 2);
        tryCompare(maLeap1, "containsMouse", true, 500);
        tryCompare(maLeap1.ToolTip, "visible", true, 2000);

        // Moving away hides the tooltip.
        mouseMove(testCase, 2, 2);
        tryCompare(maLeap1.ToolTip, "visible", false, 1000);
    }

    // ---- Test 4: Today highlight, selected state, click selection, adjacent navigation, Today reset ----

    function test_today_selection_navigation_and_reset_with_lunar() {
        const card = createCard({
            nowDate: new Date(2025, 6, 25, 12, 0), // Today = 2025-07-25 (1/6N)
            weekStartsMonday: true
        });
        verify(card.showLunarCalendar !== undefined, "CalendarWidgetCard must expose showLunarCalendar");
        compare(card.showLunarCalendar, true);

        const todayCell = findDayCell(card, 2025, 6, 25);
        expectCellLunar(todayCell, 1, 6, 2025, true, "1/6N");

        const todayRect = cellHighlightRect(todayCell);
        verify(todayRect !== null, "today cell must have highlight rectangle");
        verify(Qt.colorEqual(todayRect.color, "#FF453A"), "today highlight must remain #FF453A, got " + todayRect.color);

        const todayGreg = cellGregorianLabel(todayCell);
        const todayLun = cellLunarLabel(todayCell);
        verify(todayGreg !== null && todayLun !== null);
        verify(Qt.colorEqual(todayGreg.color, "#FFFFFF"), "today Gregorian label must be white");
        verify(todayLun.opacity >= 0.7 && todayLun.color.a >= 0.7, "today lunar label must remain readable");

        // Click an in-month non-today cell (2025-07-24) -> selected state without changing month.
        const cell24 = findDayCell(card, 2025, 6, 24);
        verify(cell24 !== null);
        mouseClick(cell24);
        settle();
        compare(card.viewYear, 2025);
        compare(card.viewMonth, 6);
        compare(card.selectedYear, 2025);
        compare(card.selectedMonth, 6);
        compare(card.selectedDay, 24);
        const rect24 = cellHighlightRect(cell24);
        verify(rect24 !== null && rect24.color.a > 0 && rect24.border.width > 0, "selected cell must show selected highlight");
        verify(Qt.colorEqual(cellHighlightRect(findDayCell(card, 2025, 6, 25)).color, "#FF453A"),
            "today cell must keep #FF453A highlight when another date is selected");

        // Click adjacent-month spillover cell (2025-08-01) -> navigates to August 2025 and updates lunar grid.
        const aug1Spill = findDayCell(card, 2025, 7, 1);
        verify(aug1Spill !== null && aug1Spill.modelData.inMonth === false);
        mouseClick(aug1Spill);
        settle();
        compare(card.viewYear, 2025);
        compare(card.viewMonth, 7);
        compare(card.selectedYear, 2025);
        compare(card.selectedMonth, 7);
        compare(card.selectedDay, 1);
        compare(card.isViewingCurrentMonth, false);

        const aug1InMonth = findDayCell(card, 2025, 7, 1);
        verify(aug1InMonth !== null && aug1InMonth.modelData.inMonth === true);
        expectCellLunar(aug1InMonth, 8, 6, 2025, true, "8N");
        expectCellLunar(findDayCell(card, 2025, 7, 23), 1, 7, 2025, false, "1/7");

        // Click the Today pill -> returns to July 2025 with 2025-07-25 selected and highlighted.
        const todayLabels = all(card, function(item) {
            return isTextItem(item) && item.text === "Today" && item.visible;
        });
        verify(todayLabels.length === 1, "Today button must be visible when viewing another month");
        mouseClick(todayLabels[0].parent);
        settle();
        compare(card.viewYear, 2025);
        compare(card.viewMonth, 6);
        compare(card.selectedYear, 2025);
        compare(card.selectedMonth, 6);
        compare(card.selectedDay, 25);
        compare(card.isViewingCurrentMonth, true);
        expectCellLunar(findDayCell(card, 2025, 6, 25), 1, 6, 2025, true, "1/6N");
    }

    // ---- Test 5: Opt-out (showLunarCalendar: false) restores single-line geometry & clears tooltips ----

    function test_opt_out_disables_lunar_and_restores_single_line_geometry() {
        const card = createCard({
            nowDate: new Date(2025, 6, 25, 12, 0),
            weekStartsMonday: true
        });
        const innerCol = findInnerColumn(card);
        verify(innerCol !== null, "could not locate inner ColumnLayout");

        verify(card.showLunarCalendar !== undefined, "CalendarWidgetCard must expose showLunarCalendar");
        compare(card.showLunarCalendar, true);

        // Two-line mode includes both 10 px vertical margins (+20).
        const enabledHeight = card.implicitHeight;
        compare(enabledHeight, Math.round(innerCol.implicitHeight + 20),
            "enabled two-line card implicitHeight must equal Math.round(innerCol.implicitHeight + 20)");
        const enabledCellHeight = dayCells(card)[0].height;
        verify(enabledCellHeight > 21, "two-line cell height must exceed single-line 21 px");

        // Disable Vietnamese lunar dates.
        card.showLunarCalendar = false;
        settle();

        const cells = dayCells(card);
        compare(cells.length, 42);
        for (let i = 0; i < cells.length; ++i) {
            const c = cells[i];
            compare(c.modelData.lunar, null, "cell " + i + " lunar must be null when disabled");
            const visibleTexts = cellTextItems(c, true);
            compare(visibleTexts.length, 1, "cell " + i + " must only show Gregorian day when disabled");
            compare(visibleTexts[0].text, String(c.modelData.day));
            compare(c.height, 21, "cell " + i + " must restore 21 px height");
            const rect = cellHighlightRect(c);
            verify(rect !== null, "cell " + i + " missing highlight rectangle");
            compare(rect.width, 20, "cell " + i + " highlight width must be 20");
            compare(rect.height, 20, "cell " + i + " highlight height must be 20");
            compare(rect.radius, 10, "cell " + i + " highlight radius must be 10");
        }

        compare(card.implicitHeight, Math.round(innerCol.implicitHeight + 18),
            "disabled single-line card implicitHeight must restore Math.round(innerCol.implicitHeight + 18)");
        verify(enabledHeight > card.implicitHeight, "two-line card height must be taller than single-line");

        // Hover tooltip must remain empty and hidden when disabled.
        const target = findDayCell(card, 2025, 6, 25);
        const ma = cellMouseArea(target);
        verify(ma !== null);
        compare(ma.ToolTip.text, "");
        mouseMove(testCase, 2, 2);
        mouseMove(ma, ma.width / 2, ma.height / 2);
        tryCompare(ma, "containsMouse", true, 500);
        wait(Math.max((ma.ToolTip.delay || 0) + 150, 500));
        compare(ma.ToolTip.text, "");
        compare(ma.ToolTip.visible, false);
    }

    // ---- Test 6: Spillover outside 1900-2100 (1899-12-31 and 2101-01-01) ----

    function test_out_of_range_spillover_1900_and_2100() {
        // Jan 1900 Sunday-first: cell [0] is 1899-12-31 (outside range), cell [1] is 1900-01-01 (in range).
        const card1900 = createCard({
            nowDate: new Date(1900, 0, 15, 12, 0),
            weekStartsMonday: false
        });
        verify(card1900.showLunarCalendar !== undefined, "CalendarWidgetCard must expose showLunarCalendar");
        compare(card1900.showLunarCalendar, true);

        const c1899 = findDayCell(card1900, 1899, 11, 31);
        const c1900 = findDayCell(card1900, 1900, 0, 1);
        verify(c1899 !== null && c1900 !== null);

        compare(c1899.modelData.lunar, null, "1899-12-31 lunar must be null");
        const lun1899 = cellLunarLabel(c1899);
        verify(lun1899 === null || lun1899.text === "", "1899-12-31 lunar text must be blank");
        compare(cellGregorianLabel(c1899).text, "31");

        const ma1899 = cellMouseArea(c1899);
        verify(ma1899 !== null);
        compare(ma1899.ToolTip.text, "");
        mouseMove(testCase, 2, 2);
        mouseMove(ma1899, ma1899.width / 2, ma1899.height / 2);
        tryCompare(ma1899, "containsMouse", true, 500);
        wait(Math.max((ma1899.ToolTip.delay || 0) + 150, 500));
        compare(ma1899.ToolTip.visible, false);

        expectCellLunar(c1900, 1, 12, 1899, false, "1/12");
        compare(cellMouseArea(c1900).ToolTip.text, "Vietnamese lunar date: 1/12/1899");

        // Uniform row height (no reflow) across all 42 cells.
        const cells1900 = dayCells(card1900);
        compare(cells1900.length, 42);
        const expectedHeight1900 = c1900.height;
        for (let i = 0; i < cells1900.length; ++i) {
            compare(cells1900[i].height, expectedHeight1900, "1900 grid cell " + i + " must keep uniform row height");
        }
        compare(c1899.mapToItem(card1900, 0, 0).y, c1900.mapToItem(card1900, 0, 0).y,
            "1899-12-31 and 1900-01-01 must sit on the same row without reflow");

        // Dec 2100 Monday-first: 2100-12-31 is in range, 2101-01-01 is trailing spillover outside range.
        const card2100 = createCard({
            nowDate: new Date(2100, 11, 15, 12, 0),
            weekStartsMonday: true
        });
        const c2100 = findDayCell(card2100, 2100, 11, 31);
        const c2101 = findDayCell(card2100, 2101, 0, 1);
        verify(c2100 !== null && c2101 !== null);

        expectCellLunar(c2100, 1, 12, 2100, false, "1/12");
        compare(cellMouseArea(c2100).ToolTip.text, "Vietnamese lunar date: 1/12/2100");

        compare(c2101.modelData.lunar, null, "2101-01-01 lunar must be null");
        const lun2101 = cellLunarLabel(c2101);
        verify(lun2101 === null || lun2101.text === "", "2101-01-01 lunar text must be blank");
        compare(cellGregorianLabel(c2101).text, "1");

        const ma2101 = cellMouseArea(c2101);
        verify(ma2101 !== null);
        compare(ma2101.ToolTip.text, "");
        mouseMove(testCase, 2, 2);
        mouseMove(ma2101, ma2101.width / 2, ma2101.height / 2);
        tryCompare(ma2101, "containsMouse", true, 500);
        wait(Math.max((ma2101.ToolTip.delay || 0) + 150, 500));
        compare(ma2101.ToolTip.visible, false);

        const cells2100 = dayCells(card2100);
        compare(cells2100.length, 42);
        const expectedHeight2100 = c2100.height;
        for (let i = 0; i < cells2100.length; ++i) {
            compare(cells2100[i].height, expectedHeight2100, "2100 grid cell " + i + " must keep uniform row height");
        }
    }

    // ---- Test 7: Constrained 250 px card width on Dec 2033 (1/11N) ----

    function test_constrained_250px_layout_dec_2033() {
        const card = createCard({
            width: 250,
            nowDate: new Date(2033, 11, 22, 12, 0), // Dec 22, 2033 = 1/11N (widest label)
            weekStartsMonday: true
        });
        verify(card.showLunarCalendar !== undefined, "CalendarWidgetCard must expose showLunarCalendar");
        compare(card.showLunarCalendar, true);

        const widestCell = findDayCell(card, 2033, 11, 22);
        expectCellLunar(widestCell, 1, 11, 2033, true, "1/11N");

        const greg = cellGregorianLabel(widestCell);
        const lun = cellLunarLabel(widestCell);
        const rect = cellHighlightRect(widestCell);
        verify(greg !== null && lun !== null && rect !== null);

        // No clipping or truncation on 1/11N at 250 px card width.
        verify(lun.paintedWidth <= lun.width,
            "1/11N paintedWidth (" + lun.paintedWidth + ") exceeds label width (" + lun.width + ")");
        verify(lun.paintedWidth <= widestCell.width,
            "1/11N paintedWidth (" + lun.paintedWidth + ") exceeds cell width (" + widestCell.width + ")");
        compare(lun.truncated, false, "1/11N must not be truncated/elided");
        verify(greg.paintedWidth <= greg.width && greg.paintedWidth <= widestCell.width,
            "Gregorian label must fit within cell");
        compare(greg.truncated, false);

        // Non-overlapping vertically and contained within cell and rounded highlight.
        const gregPos = greg.mapToItem(widestCell, 0, 0);
        const lunPos = lun.mapToItem(widestCell, 0, 0);
        const rectPos = rect.mapToItem(widestCell, 0, 0);

        verify(rect.radius > 0, "two-line highlight must be rounded");
        verify(gregPos.y + greg.height <= lunPos.y + 0.5,
            "Gregorian (" + gregPos.y + ".." + (gregPos.y + greg.height) + ") overlaps lunar (" + lunPos.y + ")");
        verify(gregPos.y >= -0.5 && lunPos.y + lun.height <= widestCell.height + 0.5,
            "labels must stay inside cell vertically");
        verify(rectPos.x >= -0.5 && rectPos.x + rect.width <= widestCell.width + 0.5
            && rectPos.y >= -0.5 && rectPos.y + rect.height <= widestCell.height + 0.5,
            "highlight rectangle must stay inside cell bounds");
        verify(gregPos.y >= rectPos.y - 0.5 && lunPos.y + lun.height <= rectPos.y + rect.height + 0.5,
            "rounded highlight must enclose both lines vertically");

        const lunCenterX = lunPos.x + (lun.width / 2);
        const lunPaintedLeft = lunCenterX - (lun.paintedWidth / 2);
        const lunPaintedRight = lunCenterX + (lun.paintedWidth / 2);
        verify(lunPaintedLeft >= rectPos.x - 0.5 && lunPaintedRight <= rectPos.x + rect.width + 0.5,
            "1/11N painted glyphs (" + lunPaintedLeft + ".." + lunPaintedRight + ") must fit inside highlight ("
            + rectPos.x + ".." + (rectPos.x + rect.width) + ")");

        // Verify all 42 cells fit cleanly and no adjacent cells overlap.
        const cells = dayCells(card);
        compare(cells.length, 42);
        const boxes = [];
        for (let i = 0; i < cells.length; ++i) {
            const c = cells[i];
            const cLun = cellLunarLabel(c);
            verify(cLun !== null, "cell " + i + " missing lunar label");
            verify(cLun.paintedWidth <= cLun.width && cLun.paintedWidth <= c.width,
                "cell " + i + " lunar text overflows at 250 px");
            compare(cLun.truncated, false, "cell " + i + " lunar text truncated at 250 px");
            const p = c.mapToItem(card, 0, 0);
            boxes.push({ x: p.x, y: p.y, w: c.width, h: c.height });
        }
        for (let i = 0; i < boxes.length; ++i) {
            for (let j = i + 1; j < boxes.length; ++j) {
                const a = boxes[i];
                const b = boxes[j];
                const separated = (a.x + a.w <= b.x + 0.5)
                    || (b.x + b.w <= a.x + 0.5)
                    || (a.y + a.h <= b.y + 0.5)
                    || (b.y + b.h <= a.y + 0.5);
                verify(separated, "cells " + i + " and " + j + " overlap at 250 px width");
            }
        }
    }

    // ---- Test 8: No recomputation on clock tick / hover / selection + showCalendarWidget gating ----

    function test_no_recomputation_and_widget_gating() {
        const card = createCard({
            nowDate: new Date(2025, 6, 25, 12, 0, 0),
            weekStartsMonday: true
        });
        verify(card.showLunarCalendar !== undefined, "CalendarWidgetCard must expose showLunarCalendar");
        compare(card.showLunarCalendar, true);

        const beforeCells = card.cells;
        compare(beforeCells.length, 42);
        verify(beforeCells[0].lunar !== null && beforeCells[0].lunar !== undefined,
            "initial cells must include computed lunar dates");

        // 1-second clock ticks within the same day must NOT rebuild cells.
        for (let s = 1; s <= 5; ++s) {
            card.nowDate = new Date(2025, 6, 25, 12, 0, s);
            settle();
            verify(card.cells === beforeCells, "cells must not recompute on 1s nowDate tick (" + s + "s)");
        }

        // Hovering a cell must NOT rebuild cells.
        const cell24 = findDayCell(card, 2025, 6, 24);
        const ma24 = cellMouseArea(cell24);
        verify(cell24 !== null && ma24 !== null);
        mouseMove(testCase, 2, 2);
        mouseMove(ma24, ma24.width / 2, ma24.height / 2);
        tryCompare(ma24, "containsMouse", true, 500);
        verify(card.cells === beforeCells, "cells must not recompute on hover");

        // Same-month click selection must NOT rebuild cells.
        mouseClick(cell24);
        settle();
        compare(card.selectedDay, 24);
        verify(card.cells === beforeCells, "cells must not recompute on same-month click selection");

        // Stepping to another month DOES rebuild cells.
        card.stepMonth(1);
        settle();
        verify(card.cells !== beforeCells, "month navigation must rebuild cells");

        // Gating when showCalendarWidget is false in NotificationCenterContent.
        const content = createContent({
            nowDate: new Date(2025, 6, 25, 12, 0),
            showCalendarWidget: false
        });
        verify(content.showLunarCalendar !== undefined, "NotificationCenterContent must expose showLunarCalendar");
        compare(content.showLunarCalendar, true, "NotificationCenterContent.showLunarCalendar must default to true");

        const innerCard = findCalendarCard(content);
        verify(innerCard !== null, "CalendarWidgetCard not found inside NotificationCenterContent");
        compare(innerCard.visible, false);
        compare(innerCard.cells.length, 42);
        for (let i = 0; i < innerCard.cells.length; ++i) {
            compare(innerCard.cells[i].lunar, null,
                "cell " + i + " lunar must be gated (null) while showCalendarWidget is false");
        }

        // Re-enabling showCalendarWidget computes lunar dates again.
        content.showCalendarWidget = true;
        settle();
        compare(innerCard.visible, true);
        expectCellLunar(findDayCell(innerCard, 2025, 6, 25), 1, 6, 2025, true, "1/6N");

        // Disabling again gates calculations back to null without clearing showLunarCalendar.
        content.showCalendarWidget = false;
        settle();
        compare(content.showLunarCalendar, true);
        for (let i = 0; i < innerCard.cells.length; ++i) {
            compare(innerCard.cells[i].lunar, null,
                "cell " + i + " lunar must return to null when showCalendarWidget is turned off");
        }
    }

    // ---- Test 9a: Option propagation through NotificationCenterContent ----

    function test_option_propagation_content() {
        const refDate = new Date(2025, 6, 25, 12, 0);

        const content = createContent({
            nowDate: refDate,
            showCalendarWidget: true
        });
        const contentCard = findCalendarCard(content);
        verify(contentCard !== null, "CalendarWidgetCard not found in NotificationCenterContent");

        verify(content.showLunarCalendar !== undefined, "NotificationCenterContent must expose showLunarCalendar");
        compare(content.showLunarCalendar, true);
        compare(contentCard.showLunarCalendar, true);
        expectCellLunar(findDayCell(contentCard, 2025, 6, 25), 1, 6, 2025, true, "1/6N");

        content.showLunarCalendar = false;
        settle();
        compare(contentCard.showLunarCalendar, false);
        for (let i = 0; i < contentCard.cells.length; ++i) {
            compare(contentCard.cells[i].lunar, null);
        }

        content.showLunarCalendar = true;
        settle();
        compare(contentCard.showLunarCalendar, true);
        expectCellLunar(findDayCell(contentCard, 2025, 6, 25), 1, 6, 2025, true, "1/6N");

        // Fresh instance starting with showLunarCalendar: false must also propagate cleanly.
        const contentOff = createContent({
            nowDate: refDate,
            showCalendarWidget: true,
            showLunarCalendar: false
        });
        const cardOff = findCalendarCard(contentOff);
        verify(cardOff !== null);
        compare(cardOff.showLunarCalendar, false);
        compare(cardOff.cells[0].lunar, null);
    }

    // ---- Test 9b: Option propagation through NotificationCenterDrawer ----

    function test_option_propagation_drawer() {
        const refDate = new Date(2025, 6, 25, 12, 0);

        const drawer = createDrawer({
            nowDate: refDate,
            showCalendarWidget: true
        });
        const drawerContent = findNotificationContent(drawer);
        const drawerCard = findCalendarCard(drawer);
        verify(drawerContent !== null, "NotificationCenterContent not found in NotificationCenterDrawer");
        verify(drawerCard !== null, "CalendarWidgetCard not found in NotificationCenterDrawer");

        verify(drawer.showLunarCalendar !== undefined, "NotificationCenterDrawer must expose showLunarCalendar");
        compare(drawer.showLunarCalendar, true);
        compare(drawerContent.showLunarCalendar, true);
        compare(drawerCard.showLunarCalendar, true);

        drawer.showLunarCalendar = false;
        settle();
        compare(drawerContent.showLunarCalendar, false);
        compare(drawerCard.showLunarCalendar, false);
        for (let i = 0; i < drawerCard.cells.length; ++i) {
            compare(drawerCard.cells[i].lunar, null);
        }

        drawer.showLunarCalendar = true;
        settle();
        compare(drawerContent.showLunarCalendar, true);
        compare(drawerCard.showLunarCalendar, true);

        // Fresh drawer starting with showLunarCalendar: false must also propagate cleanly.
        const drawerOff = createDrawer({
            nowDate: refDate,
            showCalendarWidget: true,
            showLunarCalendar: false
        });
        const drawerCardOff = findCalendarCard(drawerOff);
        verify(drawerCardOff !== null);
        compare(drawerCardOff.showLunarCalendar, false);
        compare(drawerCardOff.cells[0].lunar, null);
    }

    // ---- Test 10: configGeneral.qml checkbox and preference preservation ----

    function test_config_general_lunar_checkbox() {
        const comp = Qt.createComponent(Qt.resolvedUrl("plasmoids/notifications/contents/ui/config/configGeneral.qml"));
        verify(comp.status === Component.Ready, "configGeneral.qml did not load: " + comp.errorString());
        const page = createTemporaryObject(comp, testCase, {
            width: 520,
            height: 640,
            historySourceComponent: stubHistoryComponent
        });
        verify(page !== null, "configGeneral.qml was not created");
        settle();

        const checkboxes = all(page, function(item) {
            return item && typeof item.checked === "boolean" && typeof item.text === "string" && item.checkState !== undefined;
        });
        function checkboxByText(label) {
            for (let i = 0; i < checkboxes.length; ++i) {
                if (checkboxes[i].text === label) {
                    return checkboxes[i];
                }
            }
            return null;
        }

        const calCheck = checkboxByText("Show Interactive Monthly Calendar widget");
        const mondayCheck = checkboxByText("Start week on Monday");
        verify(calCheck !== null, "Calendar widget checkbox not found");
        verify(mondayCheck !== null, "Start week on Monday checkbox not found");

        verify(page.cfg_showLunarCalendar !== undefined, "configGeneral.qml must expose cfg_showLunarCalendar");
        compare(typeof page.cfg_showLunarCalendar, "boolean", "cfg_showLunarCalendar must be a boolean");

        const lunarCheck = checkboxByText("Show Vietnamese lunar dates");
        verify(lunarCheck !== null, "CheckBox 'Show Vietnamese lunar dates' not found");
        compare(lunarCheck.parent, mondayCheck.parent, "lunar setting must sit alongside Monday-first preference");

        // Linked to cfg_showLunarCalendar.
        page.cfg_showCalendarWidget = true;
        page.cfg_showLunarCalendar = true;
        settle();
        compare(lunarCheck.enabled, true);
        compare(lunarCheck.checked, true);

        lunarCheck.checked = false;
        settle();
        compare(page.cfg_showLunarCalendar, false);

        lunarCheck.checked = true;
        settle();
        compare(page.cfg_showLunarCalendar, true);

        // Disabling the calendar widget disables the lunar checkbox WITHOUT clearing the saved preference.
        page.cfg_showCalendarWidget = false;
        settle();
        compare(calCheck.checked, false);
        compare(lunarCheck.enabled, false, "lunar checkbox must be disabled when calendar widget is off");
        compare(lunarCheck.checked, true, "lunar checkbox must stay checked when calendar widget is turned off");
        compare(page.cfg_showLunarCalendar, true, "cfg_showLunarCalendar preference must not be cleared");

        // Re-enabling restores interactive state with saved preference intact.
        page.cfg_showCalendarWidget = true;
        settle();
        compare(lunarCheck.enabled, true);
        compare(lunarCheck.checked, true);
        compare(page.cfg_showLunarCalendar, true);

        // Same preservation when the saved preference is false.
        page.cfg_showLunarCalendar = false;
        settle();
        page.cfg_showCalendarWidget = false;
        settle();
        compare(lunarCheck.enabled, false);
        compare(lunarCheck.checked, false);
        compare(page.cfg_showLunarCalendar, false);

        page.cfg_showCalendarWidget = true;
        settle();
        compare(lunarCheck.enabled, true);
        compare(lunarCheck.checked, false);
        compare(page.cfg_showLunarCalendar, false);
    }
}
