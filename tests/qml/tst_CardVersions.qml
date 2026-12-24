import QtQuick
import QtQuick.Controls
import QtTest

// A card whose message gets another version while it is pressed or has the keyboard, and what a
// sender writes.
PlainCardCase {
    id: testCase
    name: "CardVersions"

    // ---- the same message in another version ----

    // `what`: "text" and "title" reword it, "target" sends its buttons elsewhere, "time" changes
    // neither.
    function version(kind, what) {
        const list = pressRows(kind, 1000);
        for (const row of list) {
            if (what === "text") {
                row.body = "Two line " + row.notificationId;
            } else if (what === "title") {
                row.summary = "Another " + row.notificationId;
            } else if (what === "time") {
                row.timeMs += 1000;
            } else if (kind === "body") {
                row.hasDefaultAction = false;
                row.actionsJson = JSON.stringify([{ name: "open", label: "Open" }]);
            } else if (kind === "action") {
                row.actionsJson = JSON.stringify([{ name: "erase", label: "Reply" }, { name: "mark", label: "Mark" }]);
            } else if (kind === "link") {
                row.linksJson = JSON.stringify([{ url: "https://elsewhere.net/", host: "example.org" }]);
            } else {
                row.appName = "iPhone · Telegram";
            }
        }
        return list;
    }

    // A card whose buttons are on screen, and the middle of the one of `kind`.
    function readyToPress(kind) {
        createPlain(pressRows(kind, 1000));
        if (kind === "web") {
            expandAll();
        }
        view().positionViewAtIndex(1, ListView.Beginning);
        settle();
        const pressed = cardAt(1);
        const target = targetIn(kind, pressed);
        verify(target !== null && target !== undefined && target.visible, "nothing to press");
        return { card: pressed, target: target, at: target.mapToItem(testCase, target.width / 2, target.height / 2) };
    }

    function pressAndChange(data, what) {
        const found = readyToPress(data.kind);
        const at = found.at;
        const key = found.card.rowKey;
        let touch = null;
        if (data.how === "touch") {
            touch = touchEvent(testCase);
            touch.press(0, testCase, at.x, at.y).commit();
        } else {
            mouseMove(testCase, at.x, at.y);
            mousePress(testCase, at.x, at.y);
        }
        change(version(data.kind, what));
        // Or the release shows nothing: the same card, with a button still under the pointer.
        compare(found.card.rowKey, key);
        const target = targetIn(data.kind, found.card) || textIn(found.card, "Another " + key.slice(2));
        const now = target.mapToItem(testCase, 0, 0);
        verify(now.x <= at.x && at.x <= now.x + target.width && now.y <= at.y && at.y <= now.y + target.height,
            "the button moved away");
        if (touch) {
            touch.release(0, testCase, at.x, at.y).commit();
        } else {
            mouseRelease(testCase, at.x, at.y);
        }
        wait(20);
        return found;
    }

    function versions(whats) {
        const found = [];
        for (const kind of ["body", "close", "action", "link", "web"]) {
            for (const how of ["mouse", "touch"]) {
                for (const what of whats(kind)) {
                    found.push({ tag: kind + ", " + what + ", " + how, kind: kind, what: what, how: how });
                }
            }
        }
        return found;
    }

    function test_a_press_does_not_act_on_another_version_data() {
        return versions(function(kind) {
            return kind === "close" ? ["text", "title"] : kind === "web" ? ["text", "target"] : ["text", "title", "target"];
        });
    }

    function test_a_press_does_not_act_on_another_version(data) {
        pressAndChange(data, data.what);
        compare(fake.calls.join(), "");
        compare(opened.join(), "");
        compare(closeRequests, 0);
        // The next press is on what is there now, and acts.
        const target = targetIn(data.kind, cardAt(1)) || textIn(cardAt(1), "Another 1001");
        mouseClick(target);
        verify(fake.calls.length + opened.length > 0, "the button is dead now");
    }

    function test_a_version_that_says_the_same_does_not_disturb_a_press_data() {
        return versions(function(kind) { return ["time"]; });
    }

    function test_a_version_that_says_the_same_does_not_disturb_a_press(data) {
        pressAndChange(data, "time");
        compare(fake.calls.length + opened.length, 1, fake.calls.join() + opened.join());
    }

    // A group shows its newest message, so in a burst its text changes all the time. What a press on it
    // does concerns the group, and folding a card out concerns no version.
    function test_a_new_message_does_not_disturb_a_press_on_what_stays_data() {
        const found = [];
        for (const what of ["close", "card", "iphone"]) {
            for (const other of [false, true]) {
                found.push({ tag: what + (other ? ", another row's by the release" : ""), what: what, other: other });
            }
        }
        return found;
    }

    function test_a_new_message_does_not_disturb_a_press_on_what_stays(data) {
        const list = function(first) {
            return pressRows(data.what === "iphone" ? "web" : "expand", first);
        };
        createPlain(list(1000));
        view().positionViewAtIndex(1, ListView.Beginning);
        settle();
        const pressed = cardAt(1);
        const target = data.what === "close" ? targetIn("close", pressed) : textIn(pressed, "Summary 1001");
        const at = target.mapToItem(testCase, target.width / 2, target.height / 2);
        mouseMove(testCase, at.x, at.y);
        mousePress(testCase, at.x, at.y);
        const next = list(data.other ? 5000 : 1000);
        for (const row of next) {
            row.summary = "Another " + row.notificationId;
            row.body = "Another line";
        }
        change(next);
        mouseRelease(testCase, at.x, at.y);
        wait(20);
        const unfolded = next.filter(function(row, i) { return view().model.get(i).detailsExpanded; }).length;
        const wanted = data.other || data.what === "iphone" ? ""
            : (data.what === "close" ? "close" : "toggle") + " g:1001";
        compare(fake.calls.join(), wanted);
        compare(unfolded, data.what === "iphone" && !data.other ? 1 : 0);
        compare(closeRequests, 0);
    }

    // Name and label of an action read together say the same: "mark" "as read" and "mark as" "read".
    function test_a_press_does_not_run_an_action_that_reads_alike() {
        const list = function(name, label) {
            const made = pressRows("action", 1000);
            for (const row of made) {
                row.actionsJson = JSON.stringify([{ name: name, label: label }]);
            }
            return made;
        };
        createPlain(list("mark", "as read"));
        view().positionViewAtIndex(1, ListView.Beginning);
        settle();
        const at = textIn(cardAt(1), "as read").parent.mapToItem(testCase, 8, 8);
        mouseMove(testCase, at.x, at.y);
        mousePress(testCase, at.x, at.y);
        change(list("mark as", "read"));
        const target = textIn(cardAt(1), "read").parent;
        const now = target.mapToItem(testCase, 0, 0);
        verify(now.x <= at.x && at.x <= now.x + target.width && now.y <= at.y && at.y <= now.y + target.height,
            "the button moved away");
        mouseRelease(testCase, at.x, at.y);
        wait(20);
        compare(fake.calls.join(), "");
        mouseClick(target);
        compare(fake.calls.join(), "invoke n:1001 mark as");
    }

    // A button that keeps the keyboard while it gets another address loses it: Return and Space must
    // not open what was never read.
    function test_focus_leaves_a_button_that_leads_elsewhere_data() {
        const found = [];
        for (const kind of ["link", "web"]) {
            for (const key of [["return", Qt.Key_Return, false], ["space held", Qt.Key_Space, true]]) {
                for (const away of [false, true]) {
                    found.push({ tag: key[0] + ", " + kind + (away ? ", window left" : ""), kind: kind, key: key[1],
                        held: key[2], away: away });
                }
            }
        }
        return found;
    }

    function tabToButton(kind) {
        const window = testCase.Window.window;
        activate(window);
        content.forceActiveFocus();
        for (let i = 0; i < 60; ++i) {
            keyClick(Qt.Key_Tab);
            const item = window.activeFocusItem;
            if (item && item.objectName === kind + "Button") {
                return item;
            }
        }
        fail("no " + kind + " button can be reached with Tab");
    }

    function test_focus_leaves_a_button_that_leads_elsewhere(data) {
        createPlain(pressRows(data.kind, 1000));
        if (data.kind === "web") {
            expandAll();
        }
        const button = tabToButton(data.kind);
        const window = testCase.Window.window;
        const key = cardOf(button).rowKey;
        if (data.held) {
            keyPress(data.key);
        }
        if (data.away) {
            activate(createTemporaryObject(otherWindow, testCase));
        }
        change(version(data.kind, "target"));
        compare(cardOf(button).rowKey, key, "another card");
        verify(!button.focus, "the button keeps the keyboard");
        if (data.away) {
            activate(window);
        }
        if (data.held) {
            keyRelease(data.key);
        } else {
            keyClick(data.key);
        }
        compare(opened.join(), "");
        compare(closeRequests, 0);
        verify(focusInContent(), "the focus left the panel");
    }

    function test_the_keyboard_stays_in_the_panel_when_its_button_goes_data() {
        return [{ tag: "link", kind: "link" }, { tag: "web", kind: "web" }];
    }

    function test_the_keyboard_stays_in_the_panel_when_its_button_goes(data) {
        createPlain(pressRows(data.kind, 1000));
        if (data.kind === "web") {
            expandAll();
        }
        tabToButton(data.kind);
        const list = pressRows(data.kind, 1000);
        for (const row of list) {
            row.linksJson = "";
            if (data.kind === "web") {
                row.appName = "iPhone · Mail";
            }
        }
        change(list);
        keyClick(Qt.Key_Return);
        compare(opened.join(), "");
        verify(focusInContent(), "the focus left the panel");
    }

    function test_focus_stays_on_a_button_that_leads_to_the_same_data() {
        return [{ tag: "link", kind: "link" }, { tag: "web", kind: "web" }];
    }

    function test_focus_stays_on_a_button_that_leads_to_the_same(data) {
        createPlain(pressRows(data.kind, 1000));
        if (data.kind === "web") {
            expandAll();
        }
        const button = tabToButton(data.kind);
        change(version(data.kind, "text"));
        verify(button.activeFocus, "the keyboard was taken");
        keyClick(Qt.Key_Return);
        compare(opened.length, 1);
    }

    // The controller is told which version of the message the card shows.
    function test_a_click_names_the_version_on_the_card_data() {
        return [{ tag: "body" }, { tag: "close" }, { tag: "action" }];
    }

    function test_a_click_names_the_version_on_the_card(data) {
        const list = pressRows(data.tag, 1000);
        for (const row of list) {
            row.mark = row.notificationId + 5;
        }
        createPlain(list);
        mouseClick(targetIn(data.tag, cardAt(1)));
        compare(fake.marks.join(), "1006");
    }

    // ---- what a sender writes is shown as written ----

    // Every Label under `item` that shows the mark, and whether it reads it as markup.
    function marked(item, mark) {
        const found = { shown: 0, read: [] };
        walk(item, function(each) {
            if (each.textFormat !== undefined && String(each.text).indexOf(mark) >= 0) {
                found.shown += 1;
                if (each.textFormat !== Text.PlainText) {
                    found.read.push(each.text);
                }
            }
        });
        return found;
    }

    function test_no_label_reads_a_senders_markup() {
        const name = "<b>name</b><img src=\"x\">";
        const list = rows(1, 2);
        for (const row of list) {
            Object.assign(row, { appName: name, summary: name, body: name,
                actionsJson: JSON.stringify([{ name: "a", label: name }]) });
        }
        Object.assign(list[0], { key: "g:x", isGroup: true, groupCount: 2 });
        createPlain(list, { showDevicesWidget: true, showWeatherWidget: true });
        fake.btDevices = [{ address: "1", name: name, icon: "audio-headset", hasBattery: false, batteryPercent: -1 }];
        fake.weatherData = { ok: true, location: name, condition: name, temp: 1, high: 2, low: 0, feelsLike: 1,
            humidity: 3, unit: "C", icon: "weather-clear" };
        view().contentY = view().originY;
        view().cacheBuffer = 4000;
        view().forceLayout();
        settle();
        const found = marked(content, "<img");
        // Two names, two titles or one and the header's, the action, the device, the place, the sky.
        verify(found.shown >= 8, "only " + found.shown + " labels show it");
        compare(found.read.join(" | "), "");
    }

    Component {
        id: textComponent
        Text {}
    }

    // The tooltip's Label is the style's: it would read markup, and the desktop style drops "&word ".
    function test_a_tooltip_shows_a_name_as_written_data() {
        return [{ tag: "tags", name: "<b>bold</b> mail" }, { tag: "entity", name: "a &lt;b&gt; c" },
            { tag: "ampersand", name: "AT&T mail" }, { tag: "img", name: "<img src=\"x\">" }];
    }

    function test_a_tooltip_shows_a_name_as_written(data) {
        const list = rows(1, 1);
        Object.assign(list[0], { appName: data.name, desktopEntry: "focus.me" });
        createPlain(list);
        const area = all(cardAt(0), function(c) { return c.containsMouse !== undefined; })[0];
        const tip = area.ToolTip.text;
        compare(tip.replace(/[\u200b\ufeff]/g, ""), "Switch to " + data.name);
        const read = createTemporaryObject(textComponent, testCase, { text: tip, textFormat: Text.AutoText });
        const plain = createTemporaryObject(textComponent, testCase, { text: tip, textFormat: Text.PlainText });
        compare(read.implicitWidth, plain.implicitWidth, "read as markup: " + tip);
        compare(tip.replace(/&(?!;)\S+(?=\s)/g, ""), tip, "the desktop style drops a part of it");
    }
}
