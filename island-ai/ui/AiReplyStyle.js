.pragma library
.import "AiQuickAction.js" as AiQuickAction

// Desktop per-chat reply styles matching internal/pref/reply_style.go
// and internal/broker/reply_style.go.
var maxPromptBytes = AiQuickAction.maxPromptBytes
var maxCombinedBytes = AiQuickAction.maxCombinedBytes

var choices = [
    { kind: "default", label: "Mặc định", prompt: "" },
    { kind: "concise", label: "Ngắn gọn", prompt: "Trả lời ngắn gọn, đúng trọng tâm." },
    { kind: "detailed", label: "Chi tiết", prompt: "Trả lời chi tiết, rõ ràng, có cấu trúc." },
    { kind: "professional", label: "Chuyên nghiệp", prompt: "Trả lời chuyên nghiệp, lịch sự, mạch lạc." },
    { kind: "developer", label: "Lập trình viên", prompt: "Trả lời kỹ thuật, chính xác, ưu tiên code." },
    { kind: "custom", label: "Tùy chỉnh", prompt: "" }
]

var validKinds = ["default", "concise", "detailed", "professional", "developer", "custom"]

function isValidChatId(id) {
    return typeof id === "string" && /^[0-9a-f]{32}$/.test(id)
}

function defaultStyle() {
    return { Kind: "default" }
}

function resolvePrompt(style) {
    if (!style || typeof style !== "object")
        return ""
    for (let i = 0; i < choices.length; ++i) {
        const c = choices[i]
        if (style.Kind === c.kind)
            return c.kind === "custom" ? String(style.Prompt || "") : c.prompt
    }
    return ""
}

function normalizeStyle(obj) {
    if (!obj || typeof obj !== "object" || Array.isArray(obj))
        return null
    const keys = Object.keys(obj)
    for (let i = 0; i < keys.length; ++i) {
        if (keys[i] !== "Kind" && keys[i] !== "Prompt")
            return null
    }
    if (typeof obj.Kind !== "string" || validKinds.indexOf(obj.Kind) === -1)
        return null
    if (obj.Kind !== "custom") {
        if (Object.prototype.hasOwnProperty.call(obj, "Prompt"))
            return null
        return { Kind: obj.Kind }
    }
    if (!Object.prototype.hasOwnProperty.call(obj, "Prompt") || !AiQuickAction.validPrompt(obj.Prompt))
        return null
    return { Kind: "custom", Prompt: obj.Prompt }
}

function wireStyle(style) {
    const norm = normalizeStyle(style)
    if (!norm || norm.Kind === "default")
        return null
    return norm
}

function isDefault(style) {
    return !style || style.Kind === "default"
}

function sameStyle(a, b) {
    const na = normalizeStyle(a) || defaultStyle()
    const nb = normalizeStyle(b) || defaultStyle()
    if (na.Kind !== nb.Kind)
        return false
    return na.Kind !== "custom" || na.Prompt === nb.Prompt
}

function parseStyleReply(raw, expectedChat) {
    try {
        const obj = JSON.parse(String(raw))
        if (!obj || typeof obj !== "object" || Array.isArray(obj))
            return null
        const keys = Object.keys(obj)
        if (keys.length !== 2
                || !Object.prototype.hasOwnProperty.call(obj, "Chat")
                || !Object.prototype.hasOwnProperty.call(obj, "Style"))
            return null
        if (!isValidChatId(obj.Chat))
            return null
        if (expectedChat && obj.Chat !== expectedChat)
            return null
        const style = normalizeStyle(obj.Style)
        if (!style)
            return null
        return { Chat: obj.Chat, Style: style }
    } catch (e) {
        return null
    }
}

function composedPromptBytes(stylePrompt, qaPrompt, text) {
    const s = String(stylePrompt || "")
    let q = String(qaPrompt || "")
    const t = String(text || "")
    if (q === s)
        q = ""
    let total = 0
    for (const part of [s, q, t]) {
        if (!part)
            continue
        if (total > 0)
            total += 2
        total += AiQuickAction.utf8Bytes(part)
    }
    return total
}

function utf8Bytes(s) {
    return AiQuickAction.utf8Bytes(s)
}

function invalidPromptReason(raw) {
    return AiQuickAction.invalidPromptReason(raw)
}

function budgetErrorText(maxBytes, hasStyle, hasQA) {
    if (hasStyle && hasQA)
        return "Chưa gửi được. Tin nhắn, tác vụ và phong cách trả lời quá dài (tối đa " + maxBytes + " byte), hãy rút ngắn rồi gửi lại."
    if (hasStyle)
        return "Chưa gửi được. Tin nhắn và phong cách trả lời quá dài (tối đa " + maxBytes + " byte), hãy rút ngắn rồi gửi lại."
    if (hasQA)
        return "Chưa gửi được. Tin nhắn và tác vụ quá dài (tối đa " + maxBytes + " byte), hãy rút ngắn rồi gửi lại."
    return "Chưa gửi được. Tin nhắn trống hoặc quá dài, hãy sửa rồi gửi lại."
}
