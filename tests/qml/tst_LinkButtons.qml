import QtQuick
import QtTest

// The buttons of a card: "Open link · host" for the addresses of a message and, on an unfolded card
// of the iPhone, "Open <app>". The content's openUrl is replaced, so nothing is ever opened.
HistoryViewCase {
    id: testCase
    name: "LinkButtons"

    property var opened: []
    property var closes: null

    Component {
        id: spyComponent
        SignalSpy {}
    }

    function recordOpening() {
        opened = [];
        content.openUrl = function(url) { testCase.opened.push(String(url)); };
        closes = createTemporaryObject(spyComponent, testCase, { target: content, signalName: "closeRequested" });
    }

    // One card per message, each of an application of its own, the first one newest.
    function history(list, properties) {
        newStore();
        for (let i = list.length - 1; i >= 0; --i) {
            const app = "a" + i;
            store.names.set(app, list[i].name || "App " + i);
            store.add(app);
            store.apps.get(app)[0].summary = list[i].summary;
            store.apps.get(app)[0].body = list[i].body || "";
        }
        createHistory(properties);
        recordOpening();
    }

    function buttonsOf(item) {
        return all(item, function(c) { return c.objectName === "linkButton" && c.visible; });
    }

    function webButtonsOf(item) {
        return all(item, function(c) { return c.objectName === "webButton" && c.visible; });
    }

    function texts(buttons) {
        return buttons.map(function(b) { return b.text; }).join(" | ");
    }

    function inside(button, card) {
        const at = button.mapToItem(card, 0, 0);
        verify(at.x >= 0 && at.y >= 0 && at.x + button.width <= card.width + 0.5
            && at.y + button.height <= card.height + 0.5,
            button.text + " is not inside its card: " + [at.x, at.y, button.width, button.height, card.width, card.height]);
    }

    function test_a_button_per_address_opens_it_once() {
        history([{ summary: "s", body: "see https://example.com/a?x=1&amp;y=2 and <a href=\"https://b.example/\">b</a>" }]);
        const buttons = buttonsOf(card("s"));
        compare(texts(buttons), "Open link · example.com | Open link · b.example");
        buttons.forEach(function(b) { inside(b, card("s")); });
        compare(opened.length, 0, "opened without a click");
        mouseClick(buttons[0]);
        compare(JSON.stringify(opened), JSON.stringify(["https://example.com/a?x=1&y=2"]));
        compare(closes.count, 1);
        mouseClick(buttons[1]);
        compare(JSON.stringify(opened), JSON.stringify(["https://example.com/a?x=1&y=2", "https://b.example/"]));
        compare(closes.count, 2);
        compare(fake.calls.filter(function(c) { return !c.startsWith("load"); }).join(), "");
    }

    function test_a_click_on_the_card_opens_nothing() {
        history([{ summary: "s", body: "https://example.com/" },
            { summary: "p", body: "https://example.com/", name: "iPhone · Zalo" }]);
        for (const summary of ["s", "p"]) {
            click(card(summary));
            mouseClick(textIn(card(summary), summary));
            mouseClick(textIn(card(summary), "https://example.com/"));
        }
        settle();
        compare(opened.length, 0);
        compare(closes.count, 0);
    }

    function test_a_button_does_not_also_click_its_card() {
        history([{ summary: "p", body: "https://example.com/", name: "iPhone · Zalo" }]);
        compare(card("p").detailsExpanded, false);
        mouseClick(buttonsOf(card("p"))[0]);
        settle();
        compare(opened.length, 1);
        compare(card("p").detailsExpanded, false);
    }

    function test_at_most_three_and_none_without_an_address() {
        history([{ summary: "four", body: "https://a.example https://b.example https://c.example https://d.example" },
            { summary: "none", body: "javascript:alert(1) https://u@h.example/" }]);
        compare(texts(buttonsOf(card("four"))),
            "Open link · a.example | Open link · b.example | Open link · c.example");
        buttonsOf(card("four")).forEach(function(b) { inside(b, card("four")); });
        compare(buttonsOf(card("none")).length, 0);
        compare(webButtonsOf(card("four")).length, 0);
    }

    function test_the_keyboard_opens_a_link() {
        history([{ summary: "s", body: "https://example.com/x" }]);
        const button = tabTo("linkButton");
        keyClick(Qt.Key_Return);
        compare(JSON.stringify(opened), JSON.stringify(["https://example.com/x"]));
        compare(closes.count, 1);
        keyClick(Qt.Key_Space);
        compare(opened.length, 2);
        verify(button.visualFocus || button.activeFocus);
    }

    // The web version is behind "Details": the keyboard alone must get there.
    function test_the_keyboard_unfolds_a_card() {
        history([{ summary: "m", body: "no address", name: "iPhone · Messenger" }]);
        compare(webButtonsOf(card("m")).length, 0);
        const details = tabTo("detailsButton");
        compare(details.text, "Details");
        compare(details.visualFocus, true);
        verify(details.background.border.width >= 2, "no mark of the focus");
        compare(details.Accessible.role, Accessible.Button);
        compare(details.Accessible.name, "Details");
        compare(details.Accessible.checkable, true);
        compare(details.Accessible.checked, false);
        keyClick(Qt.Key_Return);
        settle();
        compare(card("m").detailsExpanded, true);
        compare(details.text, "Show less");
        compare(details.Accessible.name, "Show less");
        compare(details.Accessible.checked, true);
        keyClick(Qt.Key_Space);
        settle();
        compare(card("m").detailsExpanded, false);
        compare(details.Accessible.checked, false);
        keyClick(Qt.Key_Enter);
        settle();
        compare(card("m").detailsExpanded, true);
        tabTo("webButton");
        keyClick(Qt.Key_Return);
        compare(JSON.stringify(opened), JSON.stringify(["https://www.facebook.com/messages/"]));
    }

    function test_the_keyboard_unfolds_a_group() {
        newStore().add("big", 2);
        createHistory();
        const header = tabTo("detailsButton");
        compare(header.text, "Expand (2)");
        keyClick(Qt.Key_Return);
        idle();
        compare(fake.pager.openApp, "big");
        compare(header.text, "Collapse");
    }

    function test_the_web_version_only_on_an_unfolded_card() {
        history([{ summary: "m", body: "https://example.com/", name: "iPhone · Messenger" },
            { summary: "b", body: "no address", name: "iPhone · Vietcombank" },
            { summary: "d", body: "no address", name: "Messenger" },
            { summary: "z", body: "no address", name: "iPhone · Zalo" }]);
        compare(webButtonsOf(card("m")).length, 0, "folded");
        compare(buttonsOf(card("m")).length, 1, "a link is shown on a folded card");
        compare(webButtonsOf(card("z")).length, 0, "folded");

        click(card("m"));
        settle();
        compare(card("m").detailsExpanded, true);
        compare(texts(webButtonsOf(card("m"))), "Open Messenger");
        inside(webButtonsOf(card("m"))[0], card("m"));
        compare(buttonsOf(card("m")).length, 1);
        mouseClick(webButtonsOf(card("m"))[0]);
        compare(JSON.stringify(opened), JSON.stringify(["https://www.facebook.com/messages/"]));
        compare(closes.count, 1);
        compare(card("m").detailsExpanded, true);

        click(card("b"));
        click(card("z"));
        settle();
        compare(webButtonsOf(card("b")).length, 0, "no button for a bank");
        compare(webButtonsOf(card("d")).length, 0, "no button for the desktop app");
        compare(texts(webButtonsOf(card("z"))), "Open Zalo");
        mouseClick(webButtonsOf(card("z"))[0]);
        compare(opened[1], "https://chat.zalo.me/");

        click(card("z"));
        settle();
        compare(webButtonsOf(card("z")).length, 0, "folded again");
    }

    function test_a_long_host_keeps_its_end() {
        const host = "accounts.google.com.verify.session.evil.example";
        history([{ summary: "long", body: "https://" + host + "/signin" },
            { summary: "short", body: "https://a.example/" }], { width: 260 });
        const button = buttonsOf(card("long"))[0];
        compare(button.text, "Open link · " + host);
        const label = all(button, function(c) { return c.objectName === "linkHost"; })[0];
        compare(label.text, host);
        compare(label.elide, Text.ElideLeft, "the end of a host is what counts");
        compare(label.truncated, true);
        verify(label.width > 60, "nothing is left of the host: " + label.width);
        inside(button, card("long"));
        const at = label.mapToItem(button, 0, 0);
        verify(at.x >= 0 && at.x + label.width <= button.width + 0.5, "the host leaves its button");
        const other = buttonsOf(card("short"))[0];
        compare(all(other, function(c) { return c.objectName === "linkHost"; })[0].truncated, false);
        verify(other.width < button.width, "a short one does not take the whole line");
    }

    // The view anchors what is being read by the heights of the cards, right after the rows change.
    function test_a_card_has_its_height_at_once() {
        history([{ summary: "s", body: "no address" }]);
        const item = card("s");
        const before = item.parent.height;
        const old = store.apps.get("a0")[0];
        store.apps.set("a0", [Object.assign({}, old, { timeMs: old.timeMs + 5, body: "https://first-host.example/ "
            + "https://second-host.example/ https://third-host.example/" })]);
        store.held = true;
        fake.pager.reload();
        while (store.pending.length > 0) {
            store.release();
        }
        compare(buttonsOf(item).length, 3, "not shown yet");
        const atOnce = item.parent.height;
        store.held = false;
        idle();
        verify(item.parent.height > before + 60, "the buttons do not wrap: " + [before, item.parent.height]);
        compare(atOnce, item.parent.height, "the height came later");
        buttonsOf(item).forEach(function(b) { inside(b, item); });
    }

    function test_a_replaced_message_brings_its_own_buttons() {
        history([{ summary: "s", body: "https://first.example/" }]);
        compare(texts(buttonsOf(card("s"))), "Open link · first.example");
        const old = store.apps.get("a0")[0];
        store.apps.set("a0", [Object.assign({}, old, { body: "https://second.example/", timeMs: old.timeMs + 5 })]);
        fake.pager.changed();
        idle();
        compare(texts(buttonsOf(card("s"))), "Open link · second.example");
        mouseClick(buttonsOf(card("s"))[0]);
        compare(JSON.stringify(opened), JSON.stringify(["https://second.example/"]));
    }

    function test_plasmas_list_has_the_buttons_too() {
        newStore();
        createHistory();
        recordOpening();
        fake.usesHistory = false;
        fake.plain = [entryOf(message(1, { links: [["https://a.example/x", "a.example"]] }))];
        fake.rowsChanged();
        tryVerify(function() { return card("Summary 1") !== null; }, 2000);
        settle();
        compare(texts(buttonsOf(card("Summary 1"))), "Open link · a.example");
        mouseClick(buttonsOf(card("Summary 1"))[0]);
        compare(JSON.stringify(opened), JSON.stringify(["https://a.example/x"]));
    }

    // As in HistoryScroll, with cards of no, one, two and three buttons.
    function test_page_change_keeps_the_card() {
        newStore().add("above", 2);
        store.add("big", 2000);
        store.apps.get("big").forEach(function(m) {
            for (let i = 0; i < m.id % 4; ++i) {
                m.body += " https://host-" + i + ".example/" + m.id;
            }
        });
        createHistory();
        openGroup("big");
        older(2);
        compare(heldCount(), 150);
        const header = indexOfKey("g:big");
        show(header + 75);
        verify(buttonsOf(content).length > 2, "no buttons on screen");
        for (let i = 0; i < 6; ++i) {
            pageAndCompare(header + 140, ListView.End, "down " + i);
        }
        for (let i = 0; i < 6; ++i) {
            pageAndCompare(header + 10, ListView.Beginning, "up " + i);
        }
    }

    function pageAndCompare(edge, mode, what) {
        store.held = true;
        show(edge, mode);
        compare(store.pending.length, 1, "no request " + what);
        const read = readCard();
        verify(read !== null, "no message on screen " + what);
        const summary = read.summaryText;
        const place = yOf(read);
        const first = fake.pager.entries()[1].message.id;
        store.release();
        verify(fake.pager.entries()[1].message.id !== first, "no page change " + what);
        verify(card(summary) !== null, summary + " is gone " + what);
        verify(Math.abs(yOf(card(summary)) - place) <= 0.5, what + ": moved by " + (yOf(card(summary)) - place));
        settle();
        wait(120);
        verify(Math.abs(yOf(card(summary)) - place) <= 0.5, what + ", later: moved by " + (yOf(card(summary)) - place));
        store.held = false;
    }
}
