import QtQuick
import QtTest

// VietnameseLunar.js: offline Vietnamese lunar calendar conversion (modern UTC+7 rules, 1900-2100).
TestCase {
    id: testCase
    name: "VietnameseLunar"

    property var lunar: null

    // Loaded dynamically in init() so the suite stays discoverable before VietnameseLunar.js exists
    // and every test fails cleanly in RED when the production helper is absent.
    function init() {
        lunar = Qt.createQmlObject('import QtQuick;'
            + ' import "plasmoids/notifications/contents/ui/VietnameseLunar.js" as Lunar; QtObject {'
            + ' readonly property var minYear: Lunar.MIN_YEAR;'
            + ' readonly property var maxYear: Lunar.MAX_YEAR;'
            + ' function solarToLunar(y, m, d) { return Lunar.solarToLunar(y, m, d); }'
            + ' function formatShort(l) { return Lunar.formatShort(l); }'
            + ' function formatDate(l) { return Lunar.formatDate(l); } }',
            testCase, Qt.resolvedUrl("probe_lunar.qml"));
    }

    function cleanup() {
        if (lunar) {
            lunar.destroy();
            lunar = null;
        }
    }

    // ---- helpers ----

    function expectLunar(sy, sm, sd, expectedDay, expectedMonth, expectedYear, expectedLeap, expectedShort, expectedFull) {
        const tag = sy + "-" + String(sm).padStart(2, "0") + "-" + String(sd).padStart(2, "0");
        const res = lunar.solarToLunar(sy, sm, sd);
        verify(res !== null && res !== undefined, tag + ": expected lunar result, got " + res);
        compare(res.day, expectedDay, tag + ": day");
        compare(res.month, expectedMonth, tag + ": month");
        compare(res.year, expectedYear, tag + ": year");
        compare(res.leap, expectedLeap, tag + ": leap");
        if (expectedShort !== undefined) {
            compare(lunar.formatShort(res), expectedShort, tag + ": formatShort");
        }
        if (expectedFull !== undefined) {
            compare(lunar.formatDate(res), expectedFull, tag + ": formatDate");
        }
        return res;
    }

    function isGregorianLeapYear(y) {
        return (y % 4 === 0 && y % 100 !== 0) || (y % 400 === 0);
    }

    function daysInGregorianMonth(y, m) {
        if (m === 2) return isGregorianLeapYear(y) ? 29 : 28;
        if (m === 4 || m === 6 || m === 9 || m === 11) return 30;
        return 31;
    }

    function checkSpanContinuity(startYear, endYear) {
        let prev = null;
        let prevTag = "";
        let monthStartedInSpan = false;
        let daysInCurrentLunarMonth = 0;

        for (let y = startYear; y <= endYear; ++y) {
            for (let m = 1; m <= 12; ++m) {
                const dim = daysInGregorianMonth(y, m);
                for (let d = 1; d <= dim; ++d) {
                    const tag = y + "-" + String(m).padStart(2, "0") + "-" + String(d).padStart(2, "0");
                    const cur = lunar.solarToLunar(y, m, d);
                    verify(cur !== null && cur !== undefined, tag + ": expected non-null lunar date");
                    verify(Number.isInteger(cur.day) && cur.day >= 1 && cur.day <= 30, tag + ": invalid lunar day " + cur.day);
                    verify(Number.isInteger(cur.month) && cur.month >= 1 && cur.month <= 12, tag + ": invalid lunar month " + cur.month);
                    verify(Number.isInteger(cur.year), tag + ": invalid lunar year " + cur.year);
                    compare(typeof cur.leap, "boolean", tag + ": leap must be boolean");

                    const expectedShort = (cur.day === 1 ? ("1/" + cur.month) : String(cur.day)) + (cur.leap ? "N" : "");
                    const expectedDate = cur.day + "/" + cur.month + "/" + cur.year;
                    compare(lunar.formatShort(cur), expectedShort, tag + ": formatShort invariant");
                    compare(lunar.formatDate(cur), expectedDate, tag + ": formatDate invariant");

                    if (prev !== null) {
                        if (cur.day === 1) {
                            verify(prev.day === 29 || prev.day === 30,
                                prevTag + " -> " + tag + ": lunar month ended on day " + prev.day);
                            if (monthStartedInSpan) {
                                verify(daysInCurrentLunarMonth === 29 || daysInCurrentLunarMonth === 30,
                                    prevTag + " -> " + tag + ": lunar month length was " + daysInCurrentLunarMonth);
                            }
                            const nextMonth = prev.month === 12 ? 1 : prev.month + 1;
                            const nextYear = prev.month === 12 ? prev.year + 1 : prev.year;
                            const normalToNext = !prev.leap && !cur.leap && cur.month === nextMonth && cur.year === nextYear;
                            const normalToLeap = !prev.leap && cur.leap && cur.month === prev.month && cur.year === prev.year;
                            const leapToNext = prev.leap && !cur.leap && cur.month === nextMonth && cur.year === nextYear;
                            verify(normalToNext || normalToLeap || leapToNext,
                                prevTag + " (" + JSON.stringify(prev) + ") -> " + tag + " (" + JSON.stringify(cur) + "): invalid lunar month transition");
                            monthStartedInSpan = true;
                            daysInCurrentLunarMonth = 1;
                        } else {
                            compare(cur.day, prev.day + 1, prevTag + " -> " + tag + ": non-consecutive lunar day");
                            compare(cur.month, prev.month, prevTag + " -> " + tag + ": month changed mid-month");
                            compare(cur.year, prev.year, prevTag + " -> " + tag + ": year changed mid-month");
                            compare(cur.leap, prev.leap, prevTag + " -> " + tag + ": leap flag changed mid-month");
                            daysInCurrentLunarMonth += 1;
                        }
                    } else {
                        monthStartedInSpan = (cur.day === 1);
                        daysInCurrentLunarMonth = 1;
                    }
                    prev = cur;
                    prevTag = tag;
                }
            }
        }
    }

    // ---- test cases ----

    function test_constants() {
        if (!lunar) return;
        compare(lunar.minYear, 1900, "MIN_YEAR must be 1900");
        compare(lunar.maxYear, 2100, "MAX_YEAR must be 2100");
    }

    function test_vietnamese_tet_and_utc7_divergences() {
        if (!lunar) return;
        // 2007: Vietnam Tet on Feb 17 (UTC+7) vs China Feb 18 (UTC+8).
        expectLunar(2007, 2, 16, 29, 12, 2006, false, "29", "29/12/2006");
        expectLunar(2007, 2, 17, 1, 1, 2007, false, "1/1", "1/1/2007");
        expectLunar(2007, 2, 18, 2, 1, 2007, false, "2", "2/1/2007");

        // Additional historical and future UTC+7 vs UTC+8 divergences.
        expectLunar(1968, 1, 29, 1, 1, 1968, false, "1/1", "1/1/1968");
        expectLunar(1985, 1, 21, 1, 1, 1985, false, "1/1", "1/1/1985");
        expectLunar(2030, 2, 2, 1, 1, 2030, false, "1/1", "1/1/2030");
    }

    function test_leap_month_6_in_2025() {
        if (!lunar) return;
        expectLunar(2025, 7, 24, 30, 6, 2025, false, "30", "30/6/2025");
        expectLunar(2025, 7, 25, 1, 6, 2025, true, "1/6N", "1/6/2025");
        expectLunar(2025, 7, 26, 2, 6, 2025, true, "2N", "2/6/2025");
    }

    function test_end_of_lunar_year_2025_and_tet_2026() {
        if (!lunar) return;
        expectLunar(2026, 2, 16, 29, 12, 2025, false, "29", "29/12/2025");
        expectLunar(2026, 2, 17, 1, 1, 2026, false, "1/1", "1/1/2026");
    }

    function test_near_midnight_utc7_new_moons_and_2033_leap_month_11() {
        if (!lunar) return;
        // 2020 leap month 4 (New Moon 2020-05-23 00:39 UTC+7).
        expectLunar(2020, 5, 22, 30, 4, 2020, false, "30", "30/4/2020");
        expectLunar(2020, 5, 23, 1, 4, 2020, true, "1/4N", "1/4/2020");

        // 2023 leap month 2 (New Moon 2023-03-22 00:23 UTC+7).
        expectLunar(2023, 3, 21, 30, 2, 2023, false, "30", "30/2/2023");
        expectLunar(2023, 3, 22, 1, 2, 2023, true, "1/2N", "1/2/2023");

        // 2033 leap month 11 (New Moon 2033-12-22 00:46 UTC+7).
        expectLunar(2033, 12, 21, 30, 11, 2033, false, "30", "30/11/2033");
        expectLunar(2033, 12, 22, 1, 11, 2033, true, "1/11N", "1/11/2033");
        expectLunar(2034, 1, 19, 29, 11, 2033, true, "29N", "29/11/2033");
        expectLunar(2034, 1, 20, 1, 12, 2033, false, "1/12", "1/12/2033");
    }

    function test_range_boundaries_and_invalid_dates() {
        if (!lunar) return;
        // Inclusive supported boundaries.
        expectLunar(1900, 1, 1, 1, 12, 1899, false, "1/12", "1/12/1899");
        expectLunar(1900, 1, 31, 1, 1, 1900, false, "1/1", "1/1/1900");
        expectLunar(2100, 12, 30, 30, 11, 2100, false, "30", "30/11/2100");
        expectLunar(2100, 12, 31, 1, 12, 2100, false, "1/12", "1/12/2100");

        // Out of range.
        compare(lunar.solarToLunar(1899, 12, 31), null, "1899-12-31 must be null");
        compare(lunar.solarToLunar(2101, 1, 1), null, "2101-01-01 must be null");

        // Invalid civil dates and non-integer inputs.
        compare(lunar.solarToLunar(1900, 2, 29), null, "1900 is not a Gregorian leap year");
        compare(lunar.solarToLunar(2100, 2, 29), null, "2100 is not a Gregorian leap year");
        compare(lunar.solarToLunar(2025, 2, 29), null, "2025-02-29 invalid");
        compare(lunar.solarToLunar(2025, 4, 31), null, "2025-04-31 invalid");
        compare(lunar.solarToLunar(2025, 0, 1), null, "month 0 invalid");
        compare(lunar.solarToLunar(2025, 13, 1), null, "month 13 invalid");
        compare(lunar.solarToLunar(2025, 1, 0), null, "day 0 invalid");
        compare(lunar.solarToLunar(2025, 1, 32), null, "day 32 invalid");
        compare(lunar.solarToLunar(NaN, 1, 1), null, "NaN year invalid");
        compare(lunar.solarToLunar(2025, NaN, 1), null, "NaN month invalid");
        compare(lunar.solarToLunar(2025, 1, NaN), null, "NaN day invalid");
        compare(lunar.solarToLunar(2025.5, 1, 1), null, "non-integer year invalid");
        compare(lunar.solarToLunar(2025, 1.5, 1), null, "non-integer month invalid");
        compare(lunar.solarToLunar(2025, 1, 1.5), null, "non-integer day invalid");
        compare(lunar.solarToLunar(Infinity, 1, 1), null, "Infinity year invalid");

        // Valid Gregorian leap day 2000-02-29 continuity with adjacent days.
        const feb28 = lunar.solarToLunar(2000, 2, 28);
        const feb29 = lunar.solarToLunar(2000, 2, 29);
        const mar01 = lunar.solarToLunar(2000, 3, 1);
        verify(feb28 !== null && feb29 !== null && mar01 !== null, "2000-02-28..2000-03-01 must all convert");
        compare(feb29.day, feb28.day + 1, "2000-02-29 follows 2000-02-28");
        compare(feb29.month, feb28.month);
        compare(feb29.year, feb28.year);
        compare(feb29.leap, feb28.leap);
        compare(mar01.day, feb29.day + 1, "2000-03-01 follows 2000-02-29");
        compare(mar01.month, feb29.month);
        compare(mar01.year, feb29.year);
        compare(mar01.leap, feb29.leap);
    }

    function test_multi_year_continuity() {
        if (!lunar) return;
        checkSpanContinuity(1900, 1900);
        checkSpanContinuity(2000, 2000);
        checkSpanContinuity(2025, 2026);
        checkSpanContinuity(2033, 2034);
        checkSpanContinuity(2100, 2100);
    }

    function test_formatting_null_and_immutability() {
        if (!lunar) return;
        compare(lunar.formatShort(null), "", "formatShort(null) must be empty");
        compare(lunar.formatShort(undefined), "", "formatShort(undefined) must be empty");
        compare(lunar.formatDate(null), "", "formatDate(null) must be empty");
        compare(lunar.formatDate(undefined), "", "formatDate(undefined) must be empty");

        const first = lunar.solarToLunar(2025, 7, 25);
        verify(first !== null, "expected valid lunar object");
        try {
            first.day = 99;
            first.month = 99;
            first.year = 1999;
            first.leap = false;
        } catch (e) {
            // Frozen objects throw in strict mode; both frozen and defensive copies satisfy immutability.
        }
        const second = lunar.solarToLunar(2025, 7, 25);
        verify(Object.isFrozen(second) || first !== second,
            "returned lunar object must be frozen or isolated from cached internal state");
        compare(second.day, 1);
        compare(second.month, 6);
        compare(second.year, 2025);
        compare(second.leap, true);
    }

    function test_bounded_cache_stress() {
        if (!lunar) return;
        // Query 500+ distinct dates spanning 1900..2100 to exercise cache eviction/repopulation.
        let count = 0;
        for (let y = 1900; y <= 2100; y += 2) {
            for (let m = 1; m <= 12; m += 2) {
                const res = lunar.solarToLunar(y, m, 15);
                verify(res !== null && res.day >= 1 && res.day <= 30 && res.month >= 1 && res.month <= 12,
                    "stress date " + y + "-" + m + "-15 failed");
                count += 1;
            }
        }
        verify(count >= 400, "expected at least 400 distinct dates queried, got " + count);

        // Re-verify earlier anchors after cache pressure.
        expectLunar(1900, 1, 1, 1, 12, 1899, false, "1/12", "1/12/1899");
        expectLunar(1968, 1, 29, 1, 1, 1968, false, "1/1", "1/1/1968");
        expectLunar(1985, 1, 21, 1, 1, 1985, false, "1/1", "1/1/1985");
        expectLunar(2007, 2, 17, 1, 1, 2007, false, "1/1", "1/1/2007");
        expectLunar(2025, 7, 25, 1, 6, 2025, true, "1/6N", "1/6/2025");
        expectLunar(2033, 12, 22, 1, 11, 2033, true, "1/11N", "1/11/2033");
        expectLunar(2100, 12, 31, 1, 12, 2100, false, "1/12", "1/12/2100");
    }
}
