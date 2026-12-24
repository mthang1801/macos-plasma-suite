.pragma library

function valid(e) {
    const count = v => typeof v === "number" && v >= 0 && Math.floor(v) === v && isFinite(v)
    return e === undefined || e === null || typeof e === "object" && !Array.isArray(e)
        && ["running", "done", "failed"].indexOf(e.State) !== -1 && count(e.Done) && count(e.Total)
        && typeof e.Name === "string" && typeof e.Folder === "string"
}

// The cleaning of the names inside the zip, so that both look alike.
function fileName(title) {
    let name = ""
    for (const c of String(title || "")) {
        const n = c.codePointAt(0)
        if (" \t\n\r\v\f/\\:*?\"<>|\u2028\u2029".indexOf(c) !== -1) {
            if (name !== "" && !name.endsWith(" "))
                name += " "
        } else if (!(n < 0x20 || n >= 0x7f && n <= 0x9f || n === 0x61c || n === 0x200e || n === 0x200f
                     || n >= 0x202a && n <= 0x202e || n >= 0x2066 && n <= 0x2069)) {
            name += c
        }
    }
    const trimmed = s => s.replace(/^[. ]+|[. ]+$/g, "")
    let cut = "", bytes = 0
    for (const c of trimmed(name)) {
        const n = c.codePointAt(0)
        bytes += n < 0x80 ? 1 : n < 0x800 ? 2 : n < 0x10000 ? 3 : 4
        if (bytes > 117)
            break
        cut += c
    }
    return trimmed(cut) || "Cuộc trò chuyện"
}

function zipName(day) {
    const two = n => (n < 10 ? "0" : "") + n
    return "island-ai-" + day.getFullYear() + "-" + two(day.getMonth() + 1) + "-" + two(day.getDate())
}

function folderOf(path) {
    return path.slice(0, path.lastIndexOf("/")) || "/"
}

function nameOf(path) {
    return path.slice(path.lastIndexOf("/") + 1)
}

function fileUrl(path) {
    return "file://" + String(path).split("/").map(encodeURIComponent).join("/")
}

// "" for a place that is not a file of this computer.
function localPath(url) {
    const s = String(url)
    if (s.indexOf("file:///") !== 0)
        return ""
    try {
        return decodeURIComponent(s.slice(7))
    } catch (e) {
        return ""
    }
}
