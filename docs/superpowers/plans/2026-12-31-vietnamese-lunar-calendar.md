# Vietnamese lunar dates in the calendar

> Use Superpowers subagent-driven development. Astra coordinates and verifies. Gemini Neon xhigh owns RED, debugging, fixes and review. Gemini Helium xhigh owns GREEN. One agent at a time.

**Goal** — Show a smaller Vietnamese lunar date beneath every civil date in the existing Notification Center calendar. Keep today's date and existing interactions clear.

**Architecture** — Use a pure QML JS helper, with explicit modern UTC+7 rules and no system locale conversion, service, network request or package. Bind the result to the existing month grid. Propagate a default-on setting along the same path as the week-start setting. Both render paths must match.

**Stack** — Qt 6, Qt Quick, Plasma configuration XML, QtTest, staged offscreen QML runner.

## Chunk 1 — Conversion, calendar and settings

### 1. Establish behavior before implementation

- [ ] Astra runs the existing Notification Center checks before edits. Inspect the shared card, configuration and both render paths.
- [ ] Neon adds focused conversion cases in tests/qml/tst_VietnameseLunar.qml. Load the real helper through the production component or a small dynamically loaded QML harness. Keep the suite discoverable before the new file exists.
- [ ] Neon adds rendered calendar tests in tests/qml/tst_LunarCalendar.qml with 42 cells, both first weekdays, adjacent Gregorian months, lunar day one, leap month, selection, today, opt-out, option propagation and constrained geometry. Exercise behavior, not source text. Fail only for absent functionality. Keep the existing regression tests unchanged.
- [ ] Run both tests separately against the original code staged by tests/qml/stage.sh and save the expected failures. Astra independently verifies RED before Helium starts.

Reference checks include [17 February 2007 in Vietnam](https://www.sggp.org.vn/ngay-mong-mot-tet-dinh-hoi-o-vn-va-tq-post190200.html), [24–26 July 2025](https://amlichvn.net/lich-van-nien/2025/7/) spanning the start of leap month six, and [16–17 February 2026](https://tphcm.baochinhphu.vn/nguoi-dan-va-du-khach-han-hoan-ngam-phao-hoa-don-giao-thua-xuan-binh-ngo-101260217022623958.htm) covering the end of the lunar year. Test month and year boundaries in multiple host time zones.

### 2. Implement the approved display

- [ ] Helium creates plasmoids/notifications/contents/ui/VietnameseLunar.js with date-only input, a leap flag and a documented supported range. Use independent calculations following the modern Vietnamese rules. Protect month boundaries, avoid recomputing the same conversion for every render and avoid unbounded caches.
- [ ] Update CalendarWidgetCard.qml to add a legible secondary line in a taller day cell. Use the underlying date of each adjacent cell. Include the month on the first day and mark a leap month. Give the full lunar date on hover. Preserve color contrast, existing click handling and the original single-line dimensions when disabled.
- [ ] Add showLunarCalendar in contents/config/main.xml and ui/config/configGeneral.qml. Wire through ui/main.qml, NotificationCenterDrawer.qml and NotificationCenterContent.qml. Disable the checkbox when the calendar is hidden without clearing the preference.
- [ ] Helium runs both new tests and the existing Notification Center suite. No test edits during GREEN.

### 3. Review and acceptance

- [ ] Neon reviews the whole change against the design, date boundaries and regressions. Require a failure demonstration before fixes.
- [ ] Astra inspects the complete diff, repeats the staged tests under Basic, Fusion and org.kde.desktop at common display scales, verifies timezone independence, tests regressions in notification and scrolling behavior, compares against the unchanged code and inspects the actual rendered layout in isolation.
- [ ] Integrate only reviewed files into the main checkout. Keep installation, desktop restart and publication separate pending explicit approval.

Review additions — use the layout and data contract in the design. Check spillover dates outside 1900–2100, narrow widths, hover explanations, both calendar entry points and the setting state when the widget itself is disabled. Inspect calculation dependencies and test host timezone independence.
