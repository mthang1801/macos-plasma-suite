.pragma library

// Which addresses of a message get a button, and the web version of an app of the iPhone. A message
// can come from anybody: what a button names has to be exactly where it leads. Every search here
// reads its text once, from left to right.

var most = 3;
var iPhone = "iPhone · ";

// Around a body, from Plasma; "<html/>" when nothing is left of it.
var wrapperStart = /^\s*<\?xml[^>]*\?>\s*(?:<html\s*\/>\s*|<html>)/;
var wrapperEnd = /<\/html>\s*$/;

var tagStart = /[A-Za-z\/!?]/;
var nameEnd = /[\s\/>]/g;
var attributeEnd = /[\s=\/>]/g;
var valueEnd = /[\s>]/g;
var nonSpace = /\S/g;

var scheme = /https?:\/\//gi;
var addressEnd = /[\s<>"`“”«»…]/g;
// What ends a sentence and not an address.
var punctuation = ".,;:!?'’*。，、！？：；）】」』";

var writtenAuthority = /^https?:\/\/([^\/?#]*)/i;
var controlCharacter = /[\u0000-\u001f\u007f-\u009f]/;
var plainHost = /^[a-z0-9._\-\[\]:]+$/i;

var entity = /&(#[xX]0*[0-9a-fA-F]{1,6}|#0*[0-9]{1,7}|[a-z]+);/g;
var named = new Map([["amp", "&"], ["lt", "<"], ["gt", ">"], ["quot", "\""], ["apos", "'"],
    ["nbsp", "\u00a0"], ["hellip", "…"]]);

var webVersions = new Map([
    ["Messenger", "https://www.facebook.com/messages/"],
    ["Facebook", "https://www.facebook.com/"],
    ["Zalo", "https://chat.zalo.me/"],
    ["WhatsApp", "https://web.whatsapp.com/"],
    ["Telegram", "https://web.telegram.org/"],
    ["Gmail", "https://mail.google.com/"],
    ["Instagram", "https://www.instagram.com/direct/inbox/"],
    ["X", "https://x.com/notifications"],
    ["Discord", "https://discord.com/channels/@me"],
    ["Slack", "https://app.slack.com/client"]
]);

// { name, url } for an application of the iPhone with a web version, or else null.
function webVersion(appName) {
    const full = String(appName || "");
    const name = full.startsWith(iPhone) ? full.slice(iPhone.length) : "";
    const url = webVersions.get(name);
    return url ? { name: name, url: url } : null;
}

// The addresses of a row as a string for the model, "" for none.
function linksJson(summary, body) {
    const title = String(summary || "");
    const text = String(body || "");
    // Most messages have none.
    if (title.indexOf("://") < 0 && text.indexOf("://") < 0) {
        return "";
    }
    const found = linksIn(title, text);
    return found.length > 0 ? JSON.stringify(found) : "";
}

// [{ url, host }], at most three, in the order of the text. `summary` is plain text, `body` markup
// with entities. What the sender has cut ends in "…" (so does the phone service's).
function linksIn(summary, body) {
    const list = [];
    const seen = new Set();
    searchText(String(summary || ""), list, seen);

    for (const part of read(String(body || "").replace(wrapperStart, "").replace(wrapperEnd, ""))) {
        if (list.length >= most) {
            break;
        }
        if (part.text === undefined) {
            offer(withoutSpacesAround(part.href), list, seen);
        } else {
            searchText(part.text, list, seen);
        }
    }
    return list;
}

// ---- the markup ----

// [{ text } or { href }]. Of an <a> the href counts and its text is left out; every other tag goes
// as the card drops it.
function read(markup) {
    if (markup.indexOf("<") < 0) {
        return [{ text: decode(markup) }];
    }
    const list = [];
    let pieces = [];
    let inLink = false;
    let at = 0;
    while (at < markup.length) {
        let open = markup.indexOf("<", at);
        while (open >= 0 && !tagStart.test(markup.charAt(open + 1))) {
            open = markup.indexOf("<", open + 1);
        }
        const end = open < 0 ? markup.length : open;
        if (!inLink && end > at) {
            pieces.push(markup.slice(at, end));
        }
        if (open < 0) {
            break;
        }
        const tag = readTag(markup, open);
        if (tag === null) {
            break;                         // not closed: nothing is taken from here on
        }
        at = tag.end;
        if (tag.name === "a") {
            if (tag.closing) {
                inLink = false;
            } else if (tag.href !== null) {
                list.push({ text: decode(pieces.join("")) }, { href: decode(tag.href) });
                pieces = [];
                inLink = !tag.selfClosing;
            }
        } else if (inLink) {
            continue;
        } else if (tag.name === "br") {
            pieces.push("\n");
        } else if (tag.closing && /^(p|div|li|tr)$/.test(tag.name)) {
            pieces.push("\n");
        }
    }
    list.push({ text: decode(pieces.join("")) });
    return list;
}

// Where the next of these one-character patterns is, -1 for none. test() builds no match, exec() would.
function find(pattern, text, from) {
    pattern.lastIndex = from;
    return pattern.test(text) ? pattern.lastIndex - 1 : -1;
}

// The tag at `open`: { name, closing, selfClosing, href, end }, or null when it is not closed.
function readTag(markup, open) {
    if (markup.startsWith("<!--", open)) {
        const close = markup.indexOf("-->", open + 4);
        return close < 0 ? null : { name: "!", closing: false, selfClosing: false, href: null, end: close + 3 };
    }
    // Without a ">" anywhere behind it there is nothing to walk through.
    if (markup.indexOf(">", open) < 0) {
        return null;
    }
    const closing = markup.charAt(open + 1) === "/";
    let at = open + (closing ? 2 : 1);
    let end = find(nameEnd, markup, at);
    if (end < 0) {
        return null;
    }
    const name = markup.slice(at, end).toLowerCase();
    let href = null;
    let selfClosing = false;
    at = end;
    for (;;) {
        at = find(nonSpace, markup, at);
        if (at < 0) {
            return null;
        }
        const first = markup.charAt(at);
        if (first === ">") {
            return { name: name, closing: closing, selfClosing: selfClosing, href: href, end: at + 1 };
        }
        if (first === "/") {
            selfClosing = markup.charAt(at + 1) === ">";
            ++at;
            continue;
        }
        end = find(attributeEnd, markup, at + 1);
        if (end < 0) {
            return null;
        }
        const isHref = end - at === 4 && markup.slice(at, end).toLowerCase() === "href";
        at = find(nonSpace, markup, end);
        if (at < 0) {
            return null;
        }
        let value = "";
        if (markup.charAt(at) === "=") {
            at = find(nonSpace, markup, at + 1);
            if (at < 0) {
                return null;
            }
            const quote = markup.charAt(at);
            if (quote === "\"" || quote === "'") {
                end = markup.indexOf(quote, at + 1);
                if (end < 0) {
                    return null;
                }
                value = markup.slice(at + 1, end);
                at = end + 1;
            } else {
                end = find(valueEnd, markup, at);
                if (end < 0) {
                    return null;
                }
                value = markup.slice(at, end);
                at = end;
            }
        }
        // As in HTML, the first one of a name counts.
        if (isHref && href === null) {
            href = value;
        }
    }
}

function decode(text) {
    if (text.indexOf("&") < 0) {
        return text;
    }
    return text.replace(entity, function(whole, name) {
        if (name.charAt(0) !== "#") {
            return named.has(name) ? named.get(name) : whole;
        }
        const hex = name.charAt(1) === "x" || name.charAt(1) === "X";
        const code = parseInt(name.slice(hex ? 2 : 1), hex ? 16 : 10);
        return code <= 0x10ffff ? String.fromCodePoint(code) : whole;
    });
}

// ---- the addresses ----

function searchText(text, list, seen) {
    let from = 0;
    while (list.length < most) {
        scheme.lastIndex = from;
        if (!scheme.test(text)) {
            return;
        }
        from = scheme.lastIndex;
        // "http://" or "https://": the letter before "://" tells which.
        const last = text.charAt(from - 4);
        const start = from - (last === "p" || last === "P" ? 7 : 8);
        // "xhttps://" and "git+https://" are other schemes.
        if (start > 0 && /[A-Za-z0-9+.\-]/.test(text.charAt(start - 1))) {
            continue;
        }
        let end = find(addressEnd, text, from);
        end = end < 0 ? text.length : end;
        from = end;
        if (text.charAt(end) !== "…") {
            offer(text.slice(start, withoutPunctuation(text, start, end)), list, seen);
        }
    }
}

// Where the address ends without the punctuation behind it. A bracket that has its pair inside the
// address stays.
function withoutPunctuation(text, start, end) {
    // Most end with neither: nothing to count.
    const final = text.charAt(end - 1);
    if (punctuation.indexOf(final) < 0 && final !== ")" && final !== "]" && final !== "}") {
        return end;
    }
    let round = 0;
    let square = 0;
    let curly = 0;
    for (let i = start; i < end; ++i) {
        const each = text.charAt(i);
        round += each === ")" ? 1 : each === "(" ? -1 : 0;
        square += each === "]" ? 1 : each === "[" ? -1 : 0;
        curly += each === "}" ? 1 : each === "{" ? -1 : 0;
    }
    for (; end > start; --end) {
        const last = text.charAt(end - 1);
        if (last === ")" && round > 0) {
            --round;
        } else if (last === "]" && square > 0) {
            --square;
        } else if (last === "}" && curly > 0) {
            --curly;
        } else if (punctuation.indexOf(last) < 0) {
            break;
        }
    }
    return end;
}

function withoutSpacesAround(text) {
    let start = 0;
    let end = text.length;
    while (start < end && text.charAt(start) === " ") {
        ++start;
    }
    while (end > start && text.charAt(end - 1) === " ") {
        --end;
    }
    return text.slice(start, end);
}

// Takes `address` when it can be named honestly: http or https, a plain host, nothing that reads as
// another one. What is kept is the parser's own form, and the host is cut out of that.
function offer(address, list, seen) {
    const written = writtenAuthority.exec(address);
    if (!written || written[1].indexOf("@") >= 0 || written[1].indexOf("\\") >= 0
            || controlCharacter.test(address) || address.endsWith("…")) {
        return;
    }
    let url = "";
    try {
        url = new URL(address).href;
    } catch (e) {
        return;
    }
    const authority = writtenAuthority.exec(url);
    // A port alone, or dots, name no host.
    if (!authority || !plainHost.test(authority[1]) || !/[a-z0-9]/i.test(authority[1].replace(/:[0-9]*$/, ""))) {
        return;
    }
    // With and without the slash it is one address.
    const rest = url.slice(authority[0].length);
    const key = authority[0] + (rest.startsWith("/") ? rest : "/" + rest);
    if (list.length < most && !seen.has(key)) {
        seen.add(key);
        list.push({ url: url, host: authority[1] });
    }
}
