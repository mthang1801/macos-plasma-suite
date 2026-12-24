import QtQuick
import QtTest

// MessageLinks.js: which addresses of a message get a button. A message can come from anybody, so
// what a button names must be exactly where it leads. Nothing is ever opened here.
TestCase {
    id: testCase
    name: "MessageLinks"

    property var links: null
    // Qt's own reading of an address, the one that opens it.
    property url asOpened

    // Loaded for each test, so that a missing file fails each one by itself.
    function init() {
        links = Qt.createQmlObject('import QtQuick;'
            + ' import "plasmoids/notifications/contents/ui/MessageLinks.js" as Links; QtObject {'
            + ' function linksIn(summary, body) { return Links.linksIn(summary, body); }'
            + ' function webVersion(name) { return Links.webVersion(name); }'
            + ' function linksJson(summary, body) { return Links.linksJson(summary, body); } }',
            testCase, Qt.resolvedUrl("probe.qml"));
    }

    function cleanup() {
        if (links) {
            links.destroy();
            links = null;
        }
    }

    // ---- helpers ----

    // What every offered address keeps: the named host is the one in it, and also the one Qt reads.
    function checkOffered(found, what) {
        verify(found.length <= 3, what + ": " + found.length + " buttons");
        for (const each of found) {
            const parts = /^(https?):\/\/([^\/?#]*)([\/?#].*)?$/.exec(each.url);
            verify(parts !== null, what + ": not an http address: " + each.url);
            compare(parts[2], each.host, what + ": the host named is not the one of " + each.url);
            verify(/^[a-z0-9._\-\[\]:]+$/i.test(each.host), what + ": not a plain host: " + each.host);
            verify(!/[\u0000-\u0020\u007f-\u009f\\]/.test(each.url), what + ": " + JSON.stringify(each.url));
            asOpened = each.url;
            compare(new URL(asOpened.toString()).href.split("/")[2].split("?")[0].split("#")[0], each.host,
                what + ": Qt opens another host for " + each.url);
        }
    }

    function offered(summary, body) {
        const found = links.linksIn(summary, body);
        checkOffered(found, JSON.stringify([summary, body]).slice(0, 200));
        return found;
    }

    function urls(summary, body) {
        return offered(summary, body).map(function(each) { return each.url; }).join(" ");
    }

    function hosts(summary, body) {
        return offered(summary, body).map(function(each) { return each.host; }).join(" ");
    }

    // ---- what is found ----

    function test_plain_text_data() {
        const whole = "https://example.com/a?b=1&c=2";
        return [
            { tag: "before a full stop", text: "see " + whole + "." },
            { tag: "in brackets", text: "see (" + whole + ")" },
            { tag: "in square brackets", text: "see [" + whole + "]." },
            { tag: "in quotes", text: "see \"" + whole + "\"" },
            { tag: "in single quotes", text: "see '" + whole + "'" },
            { tag: "in typed quotes", text: "xem “" + whole + "”." },
            { tag: "before a comma", text: whole + ", then" },
            { tag: "before a question mark", text: "did you see " + whole + "?" },
            { tag: "after a colon", text: "link:" + whole + "!" },
            { tag: "on its own line", text: "first\n" + whole + "\nlast" }
        ];
    }

    function test_plain_text(data) {
        for (const found of [offered("", data.text), offered(data.text, "")]) {
            compare(found.length, 1);
            compare(found[0].url, "https://example.com/a?b=1&c=2");
            compare(found[0].host, "example.com");
        }
    }

    function test_a_bracket_of_the_address_stays() {
        compare(urls("", "https://en.wikipedia.org/wiki/A_(b)"), "https://en.wikipedia.org/wiki/A_(b)");
        compare(urls("", "(see https://en.wikipedia.org/wiki/A_(b))."), "https://en.wikipedia.org/wiki/A_(b)");
        compare(urls("", "https://a.example/x[1]]"), "https://a.example/x[1]");
    }

    function test_escaped_text() {
        compare(urls("", "https://example.com/a?x=1&amp;y=2"), "https://example.com/a?x=1&y=2");
        compare(urls("", "&lt;https://example.com/x&gt;"), "https://example.com/x");
        compare(urls("", "&quot;https://example.com/x&quot; &apos;https://example.com/y&#39;"),
            "https://example.com/x https://example.com/y");
        compare(urls("", "see https://example.com/x&nbsp;now"), "https://example.com/x");
    }

    function test_markup() {
        compare(urls("", "<a href=\"https://a.example/full\">https://a.example/sh…</a>"), "https://a.example/full");
        compare(urls("", "<a href=\"https://a.example/?x=1&amp;y=2\">here</a>"), "https://a.example/?x=1&y=2");
        compare(urls("", "<img src=\"https://i.example/x.png\"> a <img src=\"https://i.example/y.png\"/>"), "");
        compare(urls("<https://a.example/x>", ""), "https://a.example/x");
        // As Plasma passes a body on.
        compare(urls("", "<?xml version=\"1.0\"?><html>see https://a.example/x<br/>"
            + "<a href=\"https://b.example/\">b</a></html>\n"), "https://a.example/x https://b.example/");
        compare(urls("", "<?xml version=\"1.0\"?><html/>\n"), "");
    }

    function test_same_address_once() {
        compare(urls("https://a.example/x", "https://a.example/x and HTTPS://A.Example/x"
            + " <a href=\"https://a.example/x\">x</a>"), "https://a.example/x");
        compare(urls("", "https://a.example https://a.example/"), "https://a.example");
    }

    function test_at_most_three() {
        compare(urls("https://a.example", "https://b.example https://c.example https://d.example"),
            "https://a.example https://b.example https://c.example");
        // What is refused takes no place.
        compare(urls("", "ftp://x https://u@h.example https://a.example https://a.example https://b.example"),
            "https://a.example https://b.example");
    }

    function test_order_as_in_the_text() {
        compare(urls("", "https://b.example then <a href=\"https://a.example\">a</a> and https://c.example"),
            "https://b.example https://a.example https://c.example");
        compare(urls("https://t.example", "<a href=\"https://a.example\">a</a>"),
            "https://t.example https://a.example");
    }

    function test_hosts_without_a_letter_but_with_a_number_stay() {
        compare(hosts("", "https://[::1]:8080/x https://192.168.1.1/y"), "[::1]:8080 192.168.1.1");
    }

    function test_refused_data() {
        return [
            { tag: "javascript", text: "javascript:alert(1)" },
            { tag: "file", text: "file:///etc/passwd" },
            { tag: "ftp", text: "ftp://example.com/x" },
            { tag: "no host", text: "https:///x" },
            { tag: "nothing after the slashes", text: "https://" },
            { tag: "a port and no host", text: "https://:8080/x" },
            { tag: "a dot for a host", text: "https://./x" },
            { tag: "two dots for a host", text: "https://../x" },
            { tag: "dots and a port", text: "https://...:8080/x" },
            { tag: "a user name", text: "https://google.com@evil.example/" },
            { tag: "a password", text: "https://:google.com@evil.example/" },
            { tag: "an empty user name", text: "https://@evil.example/" },
            { tag: "a backslash", text: "https://example.com\\@evil.example/" },
            { tag: "a space in the host", text: "https://exa mple.com", href: true },
            { tag: "a control character", text: "https://exa\u0001mple.com/" },
            { tag: "a control character in the path", text: "https://example.com/a\u007fb" },
            { tag: "before the sign of a cut", text: "https://example.com/abc…" },
            { tag: "a full stop before the sign of a cut", text: "https://example.com.…" }
        ];
    }

    function test_refused(data) {
        const inHref = "<a href=\"" + data.text + "\">x</a>";
        compare(urls("", inHref), "", "as the address of a link");
        // In running text "exa mple.com" is the address "https://exa" and a word.
        if (!data.href) {
            compare(urls(data.text, ""), "", "in the title");
            compare(urls("", data.text), "", "in the message");
        }
    }

    function test_real_host_is_named() {
        const cyrillic = offered("", "https://\u0430pple.com/x");
        compare(cyrillic.length, 1);
        compare(cyrillic[0].host, "xn--pple-43d.com");
        compare(cyrillic[0].url, "https://xn--pple-43d.com/x");
        compare(hosts("", "http://[::1]:8080/x"), "[::1]:8080");
        compare(hosts("", "http://0x7f.1/"), "127.0.0.1");
        compare(hosts("", "https://example.com:8443/x"), "example.com:8443");
    }

    // ---- cut off ----

    function bytes(text) {
        return unescape(encodeURIComponent(text)).length;
    }

    // Vietnamese words between `head` and `tail`, `total` bytes of UTF-8 in all.
    function padded(total, head, tail) {
        let filler = "";
        let left = total - bytes(head) - bytes(tail);
        verify(left >= 0, "too short: " + total);
        for (; left >= 4; left -= 4) {
            filler += "ấ ";
        }
        const text = head + filler + "x".repeat(left) + tail;
        compare(bytes(text), total);
        return text;
    }

    // As the phone service sends a message.
    function escaped(text) {
        return text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
    }

    // The phone service ends what the phone has cut with the sign (see its tests): nothing is taken
    // for cut by its length. 512 bytes of a subtitle and a text of which neither was cut, say.
    function test_a_long_text_without_the_sign_is_complete() {
        const address = "https://a.example";
        const found = "[{\"url\":\"https://a.example\",\"host\":\"a.example\"}]";
        for (const total of [509, 512, 600]) {
            const body = escaped(padded(total, "Tiêu đề\nChào ", " " + address));
            compare(links.linksJson("Zalo", body), found, total + " bytes");
        }
        compare(links.linksJson(padded(126, "", " " + address), ""), found, "a title");
    }

    function test_cut_by_the_sign() {
        compare(urls("", "see https://example.com/abc… more"), "");
        compare(urls("", "see https://example.com/abc&hellip; more"), "");
        compare(urls("https://example.com…", ""), "");
        compare(urls("", "see https://example.com/abc … more"), "https://example.com/abc");
        // As Plasma passes on a text of the iPhone that ends in one.
        compare(urls("t", "<?xml version=\"1.0\"?><html>a<br/>see https://example.com…</html>\n"), "");
    }

    // The history cuts a text at 4,096 characters and ends it with the sign.
    function test_cut_off_by_the_history() {
        const address = "https://bank.example.evil.example/long/path";
        for (let keep = 9; keep < address.length; ++keep) {
            const head = "x".repeat(4096 - keep - 2) + " ";
            const body = head + address.slice(0, keep) + "…";
            compare(body.length, 4096);
            compare(urls("", body), "", "kept " + keep);
        }
    }

    // ---- texts made to mislead ----

    function test_tricky_data() {
        const lengthy = "accounts.google.com." + "verify.".repeat(30) + "evil.example";
        return [
            { tag: "capitals", body: "HTTPS://Example.COM/Path", urls: "https://example.com/Path" },
            { tag: "an encoded at sign", body: "https://google.com%40evil.example/", urls: "" },
            { tag: "an encoded dot names the real host", body: "https://google%2ecom.evil.example/",
                urls: "https://google.com.evil.example/" },
            { tag: "a tab ends the address", body: "https://bank.example\t.evil.example/", urls: "https://bank.example" },
            { tag: "a new line ends the address", body: "https://bank.example\r\n@evil.example",
                urls: "https://bank.example" },
            { tag: "a no-break space ends it", body: "https://bank.example\u00a0.evil", urls: "https://bank.example" },
            { tag: "a new line in the address of a link",
                body: "<a href=\"https://a.example&#10;.evil.example/\">x</a>", urls: "" },
            { tag: "a tab in the address of a link", body: "<a href=\"htt\tps://a.example/\">x</a>", urls: "" },
            { tag: "nested links", body: "<a href=\"https://a.example/1\"><a href=\"https://b.example/2\">x</a>"
                + " https://c.example/3</a>",
                urls: "https://a.example/1 https://b.example/2 https://c.example/3" },
            { tag: "a link that is not closed hides its text",
                body: "<a href=\"https://a.example/\"> https://b.example", urls: "https://a.example/" },
            { tag: "a tag that is not closed", body: "see <a href=\"https://a.example/", urls: "" },
            { tag: "a quote that is not closed", body: "see <a href=\"https://a.example/>x</a>", urls: "" },
            { tag: "the first href counts",
                body: "<a href=\"https://first.example/\" href=\"https://second.example/\">x</a>",
                urls: "https://first.example/" },
            { tag: "a refused first href is not replaced",
                body: "<a href=\"javascript:x\" href=\"https://second.example/\">https://third.example</a>", urls: "" },
            { tag: "another attribute", body: "<a data-href=\"https://a.example\">x</a>", urls: "" },
            { tag: "a greater-than sign in an attribute",
                body: "<a title=\"x>y https://t.example\" href=\"https://a.example\">x</a>", urls: "https://a.example" },
            { tag: "an address without quotes", body: "<a href=https://a.example/x/>x</a>", urls: "https://a.example/x/" },
            { tag: "spaces around the address of a link", body: "<a href='  https://a.example/?q=a b  '>x</a>",
                urls: "https://a.example/?q=a%20b" },
            { tag: "a relative address", body: "<a href=\"//evil.example/x\">x</a><a href=\"https:evil.example\">y</a>",
                urls: "" },
            { tag: "an entity inside an entity", body: "https://good.example&amp;#64;evil.example/", urls: "" },
            { tag: "decoded once only", body: "https://a.example/?q=&amp;lt;x", urls: "https://a.example/?q=&lt;x" },
            { tag: "an at sign as an entity", body: "https://good.example&#64;evil.example/", urls: "" },
            { tag: "a backslash as an entity", body: "<a href=\"https://good.example&#x5C;.evil.example\">x</a>",
                urls: "" },
            { tag: "a right-to-left override in the host", body: "https://good.example\u202E/moc.live", urls: "" },
            { tag: "a right-to-left mark before", body: "\u200Fhttps://a.example/", urls: "https://a.example/" },
            { tag: "a very long host is named whole", body: "https://" + lengthy + "/x", urls: "https://" + lengthy + "/x" },
            { tag: "a port before an at sign", body: "https://example.com:443@evil.example", urls: "" },
            { tag: "a title of a cut message", summary: "Xem https://good.example.evil.exa…", urls: "" },
            { tag: "bold inside the address is what the card shows", body: "https://exa<b>mple</b>.com",
                urls: "https://example.com" },
            { tag: "a line break inside the address", body: "https://good.example<br/>.evil.example",
                urls: "https://good.example" },
            { tag: "the sign behind a tag", body: "https://good.example<b>…</b>", urls: "" },
            { tag: "a comment", body: "<!-- https://hidden.example --> <!-- > https://h.example", urls: "" },
            { tag: "stars around it", body: "**https://example.com**", urls: "https://example.com" },
            { tag: "a full stop of Chinese", body: "看 https://a.example/x。", urls: "https://a.example/x" },
            { tag: "part of another scheme", body: "xhttps://a.example git+https://b.example", urls: "" },
            { tag: "a less-than sign that starts no tag", body: "1 < 2 <3 https://a.example", urls: "https://a.example" },
            { tag: "a number that is no character", body: "https://a.example/&#99999999;",
                urls: "https://a.example/&#99999999" },
            { tag: "a lone surrogate", body: "https://a.exam\ud800ple/", urls: "" },
            { tag: "an IPv6 zone", body: "https://[fe80::1%25eth0]/", urls: "" },
            { tag: "a title is plain text", summary: "https://a.example/?x=1&amp;y=2",
                urls: "https://a.example/?x=1&amp;y=2" },
            // Letters that look like a slash or a dot: what the host really is can be seen.
            { tag: "a sign that looks like a slash", body: "https://bank.example\u2215login.evil.example/",
                urls: "https://bank.xn--examplelogin-ni5g.evil.example/" },
            { tag: "a dot of Chinese is a dot", body: "https://bank.example\u3002evil.example/",
                urls: "https://bank.example.evil.example/" },
            { tag: "a wide at sign", body: "https://bank.example\uff20evil.example/", urls: "" },
            { tag: "a wide backslash", body: "https://bank.example\uff3cevil.example/", urls: "" },
            { tag: "an at sign after the host", body: "https://a.example#@evil.example https://b.example?@evil.example",
                urls: "https://a.example#@evil.example https://b.example?@evil.example" },
            { tag: "a number for a host", body: "http://3232235777/", urls: "http://192.168.1.1/" },
            { tag: "a scheme cut in two by an invisible letter", body: "ht\u200btps://a.example", urls: "" },
            // As the card shows it: these end a line.
            { tag: "the end of a paragraph ends the address", body: "<p>https://a.example</p>.evil.example",
                urls: "https://a.example" },
            { tag: "a link without text", body: "<a href=\"https://a.example\"/> https://b.example",
                urls: "https://a.example https://b.example" },
            { tag: "an anchor without an address keeps its text", body: "<a name=x>https://a.example</a>",
                urls: "https://a.example" },
            { tag: "a brace around it", body: "{https://a.example/{id}}", urls: "https://a.example/%7Bid%7D" },
            { tag: "entities by number", body: "https://a.example/&#x41;&#66;&#x110000;",
                urls: "https://a.example/AB&#x110000" }
        ];
    }

    function test_tricky(data) {
        compare(urls(data.summary || "", data.body || ""), data.urls);
    }

    // Whatever is put together from such pieces: an offered address names its own host.
    function test_random_pieces() {
        const pieces = ["https://", "http://", "a.example", "evil.example", "@", "\\", "/", "?", "#", ".", ":",
            "8080", " ", "\n", "\t", "<a href=\"", "\">", "</a>", "<b>", "<br/>", ">", "<", "\"", "'", "(", ")",
            "[", "]", "…", "&amp;", "&#64;", "%40", "%2e", "%", "\u0430", "\u202e", "\u200b", "\u3002", "\u0001",
            "\ufffd", "::1", "xn--", "javascript:", "-", "_", "*"];
        let seed = 1;
        const random = function(below) {
            seed = (seed * 48271) % 2147483647;
            return seed % below;
        };
        let offeredCount = 0;
        for (let n = 0; n < 4000; ++n) {
            let text = random(2) ? "https://" : "";
            for (let i = random(14); i >= 0; --i) {
                text += pieces[random(pieces.length)];
            }
            offeredCount += offered(n % 2 ? text : "", n % 2 ? "" : text).length;
        }
        verify(offeredCount > 200, "too few to mean anything: " + offeredCount);
    }

    // ---- speed ----

    // Every limit in ms is one of an idle machine: see Machine.qml.
    Machine { id: machine }

    function cost(summary, body) {
        return machine.cost(function() { links.linksIn(summary, body); }, 5);
    }

    function filled(unit, length) {
        return unit.repeat(Math.ceil(length / unit.length)).slice(0, length);
    }

    function test_long_text_is_fast_data() {
        return [
            { tag: "no space", head: "", unit: "a", limit: 5 },
            { tag: "no space after a scheme", head: "https://", unit: "a", limit: 5 },
            { tag: "scheme repeated", head: "", unit: "https://", limit: 5 },
            { tag: "tag repeated", head: "", unit: "<a ", limit: 5 },
            { tag: "less-than", head: "", unit: "<", limit: 20 },
            { tag: "tag names", head: "", unit: "<b>", limit: 20 },
            { tag: "comments", head: "", unit: "<!--", limit: 20 },
            { tag: "attributes", head: "<a ", unit: "x=\"1\" ", limit: 20 },
            { tag: "a quoted value", head: "<a href=\"", unit: "x", limit: 20 },
            { tag: "links", head: "", unit: "<a href=https://a.example>", limit: 20 },
            { tag: "many addresses refused", head: "", unit: "http://@ ", limit: 20 },
            { tag: "ampersands", head: "", unit: "&", limit: 20 },
            { tag: "an entity that does not end", head: "&#", unit: "0", limit: 20 },
            { tag: "closing brackets", head: "https://a.example/", unit: ")", limit: 20 },
            { tag: "spaces in the address of a link", head: "<a href=\"", unit: " x ", limit: 20 },
            { tag: "spaces after the wrapper", head: "<?xml?><html></html>", unit: " ", limit: 20 },
            { tag: "closing wrappers", head: "<?xml?><html>", unit: "</html> ", limit: 20 },
            { tag: "cyrillic host", head: "https://", unit: "\u0430", limit: 20 },
            { tag: "dots in the host", head: "https://", unit: "a.", limit: 20 }
        ];
    }

    function test_long_text_is_fast(data) {
        const body = (data.head + filled(data.unit, 4096)).slice(0, 4096);
        const once = cost("", body);
        verify(once <= data.limit, once + " ms for 4,096 characters");
        // Eight times the text, not sixty-four times the time.
        const eight = cost("", data.head + filled(data.unit, 8 * 4096));
        verify(eight <= 16 * Math.max(once, 1) + 10, eight + " ms for eight times the text, " + once + " ms for once");
    }

    // ---- the helper for the rows ----

    function test_json_of_a_row() {
        compare(links.linksJson("t", "no address here"), "");
        compare(links.linksJson("", ""), "");
        compare(links.linksJson("t", "javascript://x"), "");
        compare(links.linksJson("t", "see https://a.example"),
            "[{\"url\":\"https://a.example\",\"host\":\"a.example\"}]");
    }

    function test_three_addresses_of_150_messages_in_10_ms() {
        const bodies = [];
        for (let i = 0; i < 150; ++i) {
            bodies.push("Some words here https://example.com/a" + i + "?x=1&amp;y=2 and <a href=\"https://b.example.org/p/"
                + i + "\">this</a> then http://c.example.net:8080/" + i + " and the end.");
        }
        const taken = machine.cost(function() {
            for (const body of bodies) {
                compare(links.linksIn("Title", body).length, 3);
            }
        }, 30);
        console.log("150 messages with three addresses: " + taken + " ms");
        verify(taken <= 10, taken + " ms");
    }

    // ---- web versions ----

    function test_web_version() {
        const apps = {
            "Messenger": "https://www.facebook.com/messages/",
            "Facebook": "https://www.facebook.com/",
            "Zalo": "https://chat.zalo.me/",
            "WhatsApp": "https://web.whatsapp.com/",
            "Telegram": "https://web.telegram.org/",
            "Gmail": "https://mail.google.com/",
            "Instagram": "https://www.instagram.com/direct/inbox/",
            "X": "https://x.com/notifications",
            "Discord": "https://discord.com/channels/@me",
            "Slack": "https://app.slack.com/client"
        };
        for (const name in apps) {
            const found = links.webVersion("iPhone · " + name);
            verify(found !== null, "none for " + name);
            compare(found.name, name);
            compare(found.url, apps[name]);
            compare(links.webVersion(name), null, "a desktop app of the same name");
        }
        for (const name of ["iPhone · Vietcombank", "iPhone · Techcombank Mobile", "iPhone · Nope", "iPhone · ",
                "iPhone · constructor", "iPhone · __proto__", "iPhone · messenger", "iPhone · Messenger Lite",
                "iPhone Messenger", "", "constructor"]) {
            compare(links.webVersion(name), null, name);
        }
    }
}
