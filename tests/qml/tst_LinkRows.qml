import QtQuick
import QtTest

// The rows of both lists carry the addresses of their message: the history's, and Plasma's own from
// Plasma's real model.
HistoryCase {
    id: testCase
    name: "LinkRows"

    function link(address, host) {
        return JSON.stringify([{ url: address, host: host }]);
    }

    function post(app, summary, body, replaces) {
        return Number(sh("notify-send -p -t 0 -a " + quoted(app) + (replaces ? " -r " + replaces : "") + " "
            + quoted(summary) + " " + quoted(body)));
    }

    function card(summary) {
        const found = rows().filter(function(each) { return each.summary === summary; });
        return found.length > 0 ? found[0] : null;
    }

    function arrived(summary) {
        tryVerify(function() { return card(summary) !== null; }, 5000, keys());
        return card(summary);
    }

    // Vietnamese words up to `total` bytes of UTF-8, `head` before them and `tail` after them.
    function padded(total, head, tail) {
        const bytes = function(text) { return unescape(encodeURIComponent(text)).length; };
        let left = total - bytes(head) - bytes(tail);
        let filler = "";
        for (; left >= 4; left -= 4) {
            filler += "ấ.";
        }
        const text = head + filler + "x".repeat(left) + tail;
        compare(bytes(text), total);
        return text;
    }

    // ---- the history ----

    function test_history_rows_carry_the_addresses() {
        failOnWarning(ourWarnings);
        // The phone service ends what the phone has cut with the sign.
        const cut = padded(512, "", " https://example.co") + "…";
        startAgent({ messages: [
            message(1, 0, "Chat", { body: "no address" }),
            message(2, 0, "Chat", { body: "<a href=\"https://a.example/x\">here</a>" }),
            message(3, 0, "iPhone · Zalo", { body: cut }),
            message(4, 0, "iPhone · Gmail", { body: padded(512, "", " https://example.co") })] });
        ctrl = historyController();
        open(ctrl);
        compare(keys(), "h:4,h:3,g:Chat\n,h:2");
        compare(row("h:4").linksJson, link("https://example.co", "example.co"));
        compare(row("h:3").linksJson, "", "cut off by the phone");
        compare(row("g:Chat\n").linksJson, "", "a header has no buttons");
        compare(row("h:2").linksJson, link("https://a.example/x", "a.example"));
        // What the pager found when the message arrived is passed on; nothing is searched here.
        ctrl.historyMessage("h:2").body = "https://other.example/";
        compare(row("h:2").linksJson, link("https://a.example/x", "a.example"));
    }

    // ---- Plasma's list ----

    function test_plasma_rows_carry_the_addresses() {
        failOnWarning(ourWarnings);
        ctrl = createController();
        post("Chat", "c1", "https://old.example/");
        post("Chat", "c2", "see https://new.example/?a=1&amp;b=2 and <a href=\"https://b.example/\">b</a>");
        arrived("c2");
        compare(rows().length, 2);
        compare(rows()[0].isGroup, true);
        compare(rows()[0].linksJson, "", "a header has no buttons");
        compare(card("c2").linksJson, JSON.stringify([
            { url: "https://new.example/?a=1&b=2", host: "new.example" },
            { url: "https://b.example/", host: "b.example" }]));
        post("Other", "o1", "nothing here");
        compare(arrived("o1").linksJson, "");
        post("Title", "https://title.example/x", "body");
        compare(arrived("https://title.example/x").linksJson, link("https://title.example/x", "title.example"));
    }

    // Plasma wraps a body, ends it with a new line and makes one break of a blank line.
    function test_plasma_rows_of_the_iphone() {
        ctrl = createController();
        post("iPhone · Zalo", "whole", "xem https://example.com/tin");
        compare(arrived("whole").linksJson, link("https://example.com/tin", "example.com"));
        post("iPhone · Gmail", "cut", padded(512, "", " https://example.co") + "…");
        compare(arrived("cut").linksJson, "");
        post("iPhone · Telegram", "cut in paragraphs", padded(512, "a\n\nb\n\nc\n\nd\n\n", " https://example.co") + "…");
        compare(arrived("cut in paragraphs").linksJson, "");
        post("iPhone · Slack", "complete and long", padded(400, "", " https://example.com"));
        compare(arrived("complete and long").linksJson, link("https://example.com", "example.com"));
    }

    function test_an_unchanged_message_of_plasma_is_not_searched_again() {
        ctrl = createController();
        const id = post("Chat", "c1", "https://first.example/");
        compare(arrived("c1").linksJson, link("https://first.example/", "first.example"));
        const cache = ctrl.plasmaRows.linkCache;
        compare(cache.size, 1);
        cache.get(id).json = "[]";
        compare(card("c1").linksJson, "[]", "searched again");
        // A replaced message brings its own.
        post("Chat", "c2", "https://second.example/", id);
        compare(arrived("c2").linksJson, link("https://second.example/", "second.example"));
        compare(cache.size, 1);
    }

    // Plasma can replace a message within the same millisecond by one of the same lengths.
    function test_a_message_of_the_same_length_is_searched_again() {
        ctrl = createController();
        const rows = ctrl.plasmaRows;
        const of = function(number, summary, body) { return rows.linksOf(number, summary, body); };
        compare(of(7, "s", "https://good.example/1"), link("https://good.example/1", "good.example"));
        compare(of(7, "s", "https://evil.example/1"), link("https://evil.example/1", "evil.example"));
        compare(of(8, "https://a.example/1", ""), link("https://a.example/1", "a.example"));
        compare(of(8, "https://b.example/1", ""), link("https://b.example/1", "b.example"));
        compare(rows.linkCache.size, 2);
    }

    function test_what_is_remembered_is_bounded() {
        ctrl = createController();
        post("Chat", "c1", "https://first.example/");
        arrived("c1");
        const cache = ctrl.plasmaRows.linkCache;
        cache.clear();
        for (let i = 0; i < 2000; ++i) {
            cache.set(-i - 1, { at: "", json: "" });
        }
        compare(card("c1").linksJson, link("https://first.example/", "first.example"));
        compare(cache.size, 2000);
        verify(!cache.has(-1), "the oldest one goes");
    }

    // ---- the model of the view ----

    function test_the_model_of_the_view_has_the_addresses() {
        const comp = Qt.createComponent(Qt.resolvedUrl(uiDir + "NotificationRows.qml"));
        verify(comp.status === Component.Ready, comp.errorString());
        let list = [{ key: "h:1", linksJson: "[1]" }, { key: "h:2" }];
        const made = createTemporaryObject(comp, testCase, { read: function() { return list; }, active: true });
        compare(made.rows.get(0).linksJson, "[1]");
        compare(made.rows.get(1).linksJson, "");
        list = [{ key: "h:1", linksJson: "[2]" }, { key: "h:2" }];
        made.sync();
        compare(made.rows.get(0).linksJson, "[2]");
    }
}
