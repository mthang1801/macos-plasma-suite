.pragma library

// Desktop quick-action presets, UTF-8 budget helpers, and template validation
// matching internal/pref/quick_action.go and internal/broker/quick_action.go.
var maxTemplates = 12
var maxNameRunes = 48
var maxPromptBytes = 1024
var maxCombinedBytes = 4096

var presets = [
    {
        id: "translate",
        label: "Dịch",
        prompt: "Dịch nội dung sang tiếng Việt tự nhiên, giữ nguyên thuật ngữ kỹ thuật, mã nguồn và định dạng."
    },
    {
        id: "summarize",
        label: "Tóm tắt",
        prompt: "Tóm tắt các ý chính ngắn gọn bằng tiếng Việt theo dạng gạch đầu dòng, giữ nguyên số liệu quan trọng."
    },
    {
        id: "rewrite",
        label: "Viết lại",
        prompt: "Viết lại nội dung bằng tiếng Việt rõ ràng, súc tích và tự nhiên hơn nhưng giữ nguyên ý gốc."
    },
    {
        id: "proofread",
        label: "Sửa chính tả",
        prompt: "Sửa lỗi chính tả, dấu câu và ngữ pháp; chỉ trả về bản đã sửa và ghi chú ngắn nếu cần."
    },
    {
        id: "explain-code",
        label: "Giải thích mã",
        prompt: "Giải thích đoạn mã này bằng tiếng Việt dễ hiểu: mục đích, luồng hoạt động chính và điểm cần lưu ý."
    },
    {
        id: "analyze-image",
        label: "Phân tích ảnh",
        prompt: "Phân tích chi tiết nội dung trong ảnh bằng tiếng Việt: mô tả bố cục, chữ nhìn thấy và điểm quan trọng."
    }
]

function utf8Bytes(s) {
    const str = String(s || "")
    let bytes = 0
    for (const ch of str) {
        const cp = ch.codePointAt(0)
        bytes += cp < 0x80 ? 1 : cp < 0x800 ? 2 : cp < 0x10000 ? 3 : 4
    }
    return bytes
}

function runeCount(s) {
    let n = 0
    for (const _ of String(s || ""))
        ++n
    return n
}

function isControlCp(cp) {
    return cp <= 0x1F || (cp >= 0x7F && cp <= 0x9F)
}

function validPrompt(s) {
    if (typeof s !== "string" || s.length === 0 || utf8Bytes(s) > maxPromptBytes || s.trim().length === 0)
        return false
    for (const ch of s) {
        const cp = ch.codePointAt(0)
        if (isControlCp(cp) && cp !== 0x09 && cp !== 0x0A)
            return false
    }
    return true
}

function invalidNameReason(rawName, existingList, skipIndex) {
    if (typeof rawName !== "string")
        return "Tên mẫu không hợp lệ."
    for (const ch of rawName) {
        const cp = ch.codePointAt(0)
        if (isControlCp(cp) || cp === 0x2028 || cp === 0x2029)
            return "Tên mẫu phải trên một dòng và không chứa ký tự điều khiển."
    }
    const name = rawName.trim()
    if (name.length === 0)
        return "Tên mẫu không được để trống."
    if (runeCount(name) > maxNameRunes)
        return "Tên mẫu tối đa " + maxNameRunes + " ký tự."
    const list = Array.isArray(existingList) ? existingList : []
    for (let i = 0; i < list.length; ++i) {
        if (i === skipIndex)
            continue
        if (list[i] && String(list[i].Name).trim() === name)
            return "Tên mẫu đã tồn tại."
    }
    return ""
}

function invalidPromptReason(rawPrompt) {
    if (typeof rawPrompt !== "string" || rawPrompt.trim().length === 0)
        return "Nội dung hướng dẫn không được để trống."
    if (utf8Bytes(rawPrompt) > maxPromptBytes)
        return "Nội dung hướng dẫn tối đa " + maxPromptBytes + " byte UTF-8."
    for (const ch of rawPrompt) {
        const cp = ch.codePointAt(0)
        if (isControlCp(cp) && cp !== 0x09 && cp !== 0x0A)
            return "Hướng dẫn không được chứa ký tự điều khiển (trừ xuống dòng và tab)."
    }
    return ""
}

function validateTemplateDraft(rawName, rawPrompt, existingList, skipIndex) {
    const nameErr = invalidNameReason(rawName, existingList, skipIndex)
    if (nameErr)
        return { ok: false, error: nameErr }
    const promptErr = invalidPromptReason(rawPrompt)
    if (promptErr)
        return { ok: false, error: promptErr }
    return {
        ok: true,
        name: String(rawName).trim(),
        prompt: String(rawPrompt)
    }
}

function combinedPromptBytes(qa, text) {
    const q = String(qa || "")
    const t = String(text || "")
    if (!q)
        return utf8Bytes(t)
    if (!t)
        return utf8Bytes(q)
    return utf8Bytes(q) + 2 + utf8Bytes(t)
}

function normalizeTemplates(list) {
    if (!Array.isArray(list) || list.length > maxTemplates)
        return null
    const out = []
    const seen = Object.create(null)
    for (let i = 0; i < list.length; ++i) {
        const it = list[i]
        if (!it || typeof it !== "object" || Array.isArray(it))
            return null
        const keys = Object.keys(it)
        if (keys.length !== 2 || !Object.prototype.hasOwnProperty.call(it, "Name")
                || !Object.prototype.hasOwnProperty.call(it, "Prompt"))
            return null
        if (typeof it.Name !== "string" || typeof it.Prompt !== "string")
            return null
        for (const ch of it.Name) {
            const cp = ch.codePointAt(0)
            if (isControlCp(cp) || cp === 0x2028 || cp === 0x2029)
                return null
        }
        const name = it.Name.trim()
        if (name.length === 0 || runeCount(name) > maxNameRunes || seen[name])
            return null
        if (!validPrompt(it.Prompt))
            return null
        seen[name] = true
        out.push({ Name: name, Prompt: it.Prompt })
    }
    return out
}

function parseTemplatesReply(raw) {
    try {
        const obj = JSON.parse(String(raw))
        if (!obj || typeof obj !== "object" || Array.isArray(obj))
            return null
        const keys = Object.keys(obj)
        if (keys.length !== 1 || keys[0] !== "Templates")
            return null
        return normalizeTemplates(obj.Templates)
    } catch (e) {
        return null
    }
}
