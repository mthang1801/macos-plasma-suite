.pragma library

// Bounds keep hostile or giant prose blocks linear and prevent excessive anchors.
var MAX_INPUT_CHARS = 16384
var MAX_LABEL_CHARS = 512
var MAX_URL_CHARS = 4096
var MAX_LINKS = 64
var MAX_PAREN_DEPTH = 16

var MONO_OPEN = "<font face=\"monospace\">"

function isSafeGoStyledHtml(s) {
    if (typeof s !== "string" || s.indexOf("<") === -1)
        return true
    return !s.replace(/<\/?(?:b|i)>|<br>|<font face="monospace">|<\/font>/g, "").includes("<")
}

function readAllowedTag(s, pos) {
    if (s.startsWith("<b>", pos))
        return { len: 3, kind: "open", name: "b" }
    if (s.startsWith("</b>", pos))
        return { len: 4, kind: "close", name: "b" }
    if (s.startsWith("<i>", pos))
        return { len: 3, kind: "open", name: "i" }
    if (s.startsWith("</i>", pos))
        return { len: 4, kind: "close", name: "i" }
    if (s.startsWith("<br>", pos))
        return { len: 4, kind: "br", name: "br" }
    if (s.startsWith(MONO_OPEN, pos))
        return { len: MONO_OPEN.length, kind: "open", name: "font" }
    if (s.startsWith("</font>", pos))
        return { len: 7, kind: "close", name: "font" }
    return null
}

function isEscaped(s, pos) {
    let bs = 0
    for (let k = pos - 1; k >= 0 && s.charCodeAt(k) === 92; --k)
        bs++
    return (bs & 1) === 1
}

function isHexCode(code) {
    return (code >= 48 && code <= 57)
        || (code >= 65 && code <= 70)
        || (code >= 97 && code <= 102)
}

function isForbiddenUrlCode(code) {
    if (code <= 0x20 || (code >= 0x7F && code <= 0x9F))
        return true
    // Reject quotes, markup, backslashes, backticks, and unsafe delimiters.
    if (code === 34 || code === 39 || code === 60 || code === 62
            || code === 92 || code === 96 || code === 94
            || code === 123 || code === 124 || code === 125)
        return true
    // Reject NBSP, line separators, BOM, and bidi controls.
    if (code === 0x00A0 || code === 0x2028 || code === 0x2029 || code === 0xFEFF
            || code === 0x200E || code === 0x200F
            || (code >= 0x202A && code <= 0x202E)
            || (code >= 0x2066 && code <= 0x2069))
        return true
    return false
}

function isValidPort(portStr) {
    if (!/^[1-9]\d{0,4}$/.test(portStr))
        return false
    const n = Number(portStr)
    return n >= 1 && n <= 65535
}

function isValidIPv6(inner) {
    if (inner.length < 2 || inner.length > 39 || !/^[0-9A-Fa-f:]+$/.test(inner))
        return false
    if (inner.indexOf(":::") !== -1)
        return false
    const parts = inner.split("::")
    if (parts.length > 2)
        return false
    const left = parts[0].length > 0 ? parts[0].split(":") : []
    const right = parts.length === 2 && parts[1].length > 0 ? parts[1].split(":") : []
    const all = left.concat(right)
    for (let i = 0; i < all.length; ++i) {
        if (!/^[0-9A-Fa-f]{1,4}$/.test(all[i]))
            return false
    }
    if (parts.length === 1)
        return all.length === 8
    return all.length >= 1 && all.length < 8
}

function isValidHost(host) {
    if (typeof host !== "string" || host.length === 0 || host.length > 253)
        return false
    if (host.charCodeAt(0) === 91) {
        if (host.charCodeAt(host.length - 1) !== 93)
            return false
        return isValidIPv6(host.slice(1, -1))
    }
    if (host.indexOf("[") !== -1 || host.indexOf("]") !== -1)
        return false
    const low = host.toLowerCase()
    if (low === "localhost")
        return true
    if (/^\d+(?:\.\d+)*$/.test(low)) {
        const octets = low.split(".")
        if (octets.length !== 4)
            return false
        for (let i = 0; i < 4; ++i) {
            if (!/^(?:0|[1-9]\d{0,2})$/.test(octets[i]) || Number(octets[i]) > 255)
                return false
        }
        return true
    }
    const labels = low.split(".")
    if (labels.length < 2)
        return false
    for (let i = 0; i < labels.length; ++i) {
        const lbl = labels[i]
        if (lbl.length === 0 || lbl.length > 63
                || !/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(lbl))
            return false
    }
    const tld = labels[labels.length - 1]
    return /^(?:[a-z]{2,63}|xn--[a-z0-9-]{2,59})$/.test(tld)
}

function isValidDecodedWebUrl(url) {
    if (typeof url !== "string" || url.length === 0 || url.length > MAX_URL_CHARS)
        return false
    if (/\s/.test(url))
        return false
    const scheme = /^(https?):\/\//i.exec(url)
    if (!scheme)
        return false
    const authStart = scheme[0].length
    let authEnd = url.length
    for (let i = authStart; i < url.length; ++i) {
        const ch = url.charCodeAt(i)
        if (ch === 47 || ch === 63 || ch === 35) { // '/', '?', '#'
            authEnd = i
            break
        }
    }
    const authority = url.slice(authStart, authEnd)
    if (authority.length === 0 || authority.indexOf("@") !== -1)
        return false

    let host = ""
    if (authority.charCodeAt(0) === 91) {
        const close = authority.indexOf("]")
        if (close === -1)
            return false
        host = authority.slice(0, close + 1)
        const tail = authority.slice(close + 1)
        if (tail.length > 0 && (tail.charCodeAt(0) !== 58 || !isValidPort(tail.slice(1))))
            return false
    } else {
        const colon = authority.indexOf(":")
        if (colon !== -1) {
            if (authority.indexOf(":", colon + 1) !== -1)
                return false
            host = authority.slice(0, colon)
            if (!isValidPort(authority.slice(colon + 1)))
                return false
        } else {
            host = authority
        }
    }
    if (!isValidHost(host))
        return false

    const rest = url.slice(authEnd)
    let depth = 0
    for (let i = 0; i < rest.length; ++i) {
        const code = rest.charCodeAt(i)
        if (isForbiddenUrlCode(code) || code === 91 || code === 93)
            return false
        if (code === 40) { // '('
            depth++
            if (depth > MAX_PAREN_DEPTH)
                return false
        } else if (code === 41) { // ')'
            depth--
            if (depth < 0)
                return false
        } else if (code === 37) { // '%'
            if (i + 2 >= rest.length
                    || !isHexCode(rest.charCodeAt(i + 1))
                    || !isHexCode(rest.charCodeAt(i + 2)))
                return false
            i += 2
        }
    }
    return depth === 0
}

function validateAndDecodeUrl(rawUrl) {
    if (typeof rawUrl !== "string" || rawUrl.length === 0 || rawUrl.length > MAX_URL_CHARS)
        return ""
    if (/\s/.test(rawUrl))
        return ""
    for (let i = 0; i < rawUrl.length; ++i) {
        if (isForbiddenUrlCode(rawUrl.charCodeAt(i)))
            return ""
    }
    // Reject Go-escaped or HTML-encoded quotes, markup, and numeric character entities.
    if (/&(?:lt|gt|quot|apos);|&#(?:x[0-9a-f]+|[0-9]+);/i.test(rawUrl))
        return ""
    // Decode Go's html.EscapeString(&) exactly once.
    const url = rawUrl.replace(/&amp;/g, "&")
    return isValidDecodedWebUrl(url) ? url : ""
}

function scanLinkAt(html, start) {
    if (start > 0 && html.charCodeAt(start - 1) === 33) // '!' image syntax
        return null
    if (isEscaped(html, start))
        return null

    const labelLimit = Math.min(html.length, start + 1 + MAX_LABEL_CHARS)
    const labelStack = []
    let labelMono = 0
    let hasVisible = false
    let closeBracket = -1

    for (let j = start + 1; j < labelLimit; ) {
        const ch = html.charCodeAt(j)
        if (ch === 60) { // '<'
            const tag = readAllowedTag(html, j)
            if (!tag || tag.kind === "br")
                return null
            if (tag.kind === "open") {
                labelStack.push(tag.name)
                if (tag.name === "font")
                    labelMono++
            } else {
                if (labelStack.length === 0 || labelStack[labelStack.length - 1] !== tag.name)
                    return null
                labelStack.pop()
                if (tag.name === "font")
                    labelMono--
            }
            j += tag.len
            continue
        }
        if (labelMono === 0) {
            if (ch === 91 && !isEscaped(html, j)) // nested '['
                return null
            if (ch === 93 && !isEscaped(html, j)) { // closing ']'
                if (labelStack.length !== 0 || !hasVisible)
                    return null
                closeBracket = j
                break
            }
        }
        if (!hasVisible && ch > 32 && !/\s/.test(html.charAt(j)))
            hasVisible = true
        j++
    }
    if (closeBracket < 0)
        return null
    if (closeBracket + 1 >= html.length || html.charCodeAt(closeBracket + 1) !== 40) // '('
        return { failTo: closeBracket + 1 }

    const uStart = closeBracket + 2
    const uLimit = Math.min(html.length, uStart + MAX_URL_CHARS + 1)
    let parenDepth = 1
    let uEnd = -1
    for (let k = uStart; k < uLimit; ++k) {
        const code = html.charCodeAt(k)
        if (code === 40) { // '('
            parenDepth++
            if (parenDepth > MAX_PAREN_DEPTH)
                break
        } else if (code === 41) { // ')'
            parenDepth--
            if (parenDepth === 0) {
                uEnd = k
                break
            }
        } else if (isForbiddenUrlCode(code)) {
            break
        }
    }
    if (uEnd < 0)
        return { failTo: closeBracket + 1 }

    const validUrl = validateAndDecodeUrl(html.slice(uStart, uEnd))
    if (validUrl.length === 0)
        return { failTo: closeBracket + 1 }

    return {
        labelHtml: html.slice(start + 1, closeBracket),
        url: validUrl,
        end: uEnd + 1
    }
}

// Convert eligible Markdown links in Go-escaped StyledText to synthetic numeric
// anchors so untrusted URLs never enter QML markup. Returns null when unchanged.
function formatStyledLinks(html) {
    if (typeof html !== "string" || html.length === 0 || html.length > MAX_INPUT_CHARS)
        return null
    if (html.indexOf("[") === -1 || html.indexOf("](") === -1)
        return null
    if (!isSafeGoStyledHtml(html))
        return null

    let out = ""
    let last = 0
    let monoDepth = 0
    const links = []
    let i = 0

    while (i < html.length) {
        const ch = html.charCodeAt(i)
        if (ch === 60) { // '<'
            const tag = readAllowedTag(html, i)
            if (!tag)
                return null
            if (tag.name === "font") {
                if (tag.kind === "open")
                    monoDepth++
                else if (monoDepth > 0)
                    monoDepth--
            }
            i += tag.len
            continue
        }
        if (ch === 91 && monoDepth === 0 && links.length < MAX_LINKS) { // '['
            const res = scanLinkAt(html, i)
            if (res && res.url) {
                const id = links.length
                links.push(res.url)
                out += html.slice(last, i)
                out += "<a href=\"" + id + "\">" + res.labelHtml + "</a>"
                i = res.end
                last = i
                continue
            }
            if (res && res.failTo > i) {
                i = res.failTo
                continue
            }
        }
        i++
    }

    if (links.length === 0)
        return null
    out += html.slice(last)
    return { text: out, links: links }
}

function lookupLink(links, anchor) {
    if (!Array.isArray(links) || typeof anchor !== "string")
        return ""
    if (!/^(?:0|[1-9]\d*)$/.test(anchor))
        return ""
    const idx = Number(anchor)
    if (idx < 0 || idx >= links.length)
        return ""
    const target = links[idx]
    return isValidDecodedWebUrl(target) ? target : ""
}
