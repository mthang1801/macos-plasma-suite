import QtQuick
import org.kde.plasma.plasma5support as Plasma5Support
import "shared/CommandSlots.js" as CommandSlots

Item {
    id: shelfCtrl

    visible: false

    property var items: []
    readonly property int count: items ? items.length : 0
    property bool draggingOut: false
    property bool persistEnabled: true
    property string statusMessage: ""

    property int reqSeq: 0
    property var pendingCommands: new Map()

    signal shelfJsonUpdated(string jsonText)
    signal runCommandRequested(string command)

    readonly property string probePath: decodeURIComponent(
        Qt.resolvedUrl("../code/privacy_probe.py").toString().replace(/^file:\/\//, "")
    )

    Plasma5Support.DataSource {
        id: shelfEngine
        engine: "executable"
        connectedSources: []

        onNewData: function(sourceName, data) {
            const meta = shelfCtrl.pendingCommands.get(sourceName);
            if (meta) {
                shelfCtrl.pendingCommands.delete(sourceName);
            }
            disconnectSource(sourceName);
            if (!meta) {
                return;
            }

            const rawOut = String(data.stdout || "").trim();
            if (rawOut.length === 0) {
                return;
            }
            let parsed = null;
            try {
                parsed = JSON.parse(rawOut);
            } catch (e) {
                return;
            }
            if (!parsed || !parsed.ok) {
                return;
            }

            if (meta.kind === "stat" && Array.isArray(parsed.files)) {
                shelfCtrl.mergeStatMetadata(parsed.files);
            } else if (meta.kind === "copy") {
                shelfCtrl.showStatus(i18n("Copied path to clipboard"));
            }
        }

        onSourceRemoved: function(sourceName) {
            CommandSlots.release(sourceName);
        }
    }

    Timer {
        id: statusResetTimer
        interval: 2200
        repeat: false
        onTriggered: shelfCtrl.statusMessage = ""
    }

    function showStatus(msg) {
        statusMessage = String(msg || "");
        if (statusMessage.length > 0) {
            statusResetTimer.restart();
        }
    }

    function shQuote(val) {
        return "'" + String(val === undefined || val === null ? "" : val).replace(/'/g, "'\\''") + "'";
    }

    function normalizeUriAndPath(raw) {
        let s = String(raw || "").trim();
        if (s.length === 0 || s.indexOf("#") === 0) {
            return null;
        }
        let uri = "";
        let path = "";
        if (s.indexOf("file://") === 0) {
            uri = s;
            try {
                path = decodeURIComponent(s.replace(/^file:\/\//, ""));
            } catch (e) {
                path = s.replace(/^file:\/\//, "");
            }
        } else if (s.indexOf("/") === 0) {
            path = s;
            uri = "file://" + s;
        } else {
            return null;
        }
        const cleaned = path.replace(/\/+$/, "");
        const slashIdx = cleaned.lastIndexOf("/");
        const name = (slashIdx >= 0 && slashIdx + 1 < cleaned.length)
            ? cleaned.slice(slashIdx + 1)
            : (cleaned || "/");
        const parentRaw = slashIdx > 0 ? cleaned.slice(0, slashIdx) : "/";
        const pSlash = parentRaw.lastIndexOf("/");
        const parentName = (pSlash >= 0 && pSlash + 1 < parentRaw.length)
            ? parentRaw.slice(pSlash + 1)
            : (parentRaw || "/");
        return {
            uri: uri,
            path: path,
            name: name,
            parentName: parentName,
            sizeText: "",
            isDir: false,
            isImage: false,
            iconName: "unknown"
        };
    }

    function saveSerialized() {
        if (!persistEnabled) {
            shelfJsonUpdated("[]");
            return;
        }
        try {
            shelfJsonUpdated(JSON.stringify(items));
        } catch (e) {}
    }

    function loadFromJson(jsonStr) {
        const raw = String(jsonStr || "").trim();
        if (raw.length === 0 || !persistEnabled) {
            items = [];
            return;
        }
        let parsed = [];
        try {
            parsed = JSON.parse(raw);
        } catch (e) {
            parsed = [];
        }
        if (!Array.isArray(parsed)) {
            items = [];
            return;
        }
        const clean = [];
        const seen = {};
        for (let i = 0; i < parsed.length && clean.length < 20; ++i) {
            const it = parsed[i];
            if (!it || !it.uri) {
                continue;
            }
            const u = String(it.uri);
            if (seen[u]) {
                continue;
            }
            seen[u] = true;
            clean.push({
                uri: u,
                path: String(it.path || ""),
                name: String(it.name || ""),
                parentName: String(it.parentName || ""),
                sizeText: String(it.sizeText || ""),
                isDir: it.isDir === true,
                isImage: it.isImage === true,
                iconName: String(it.iconName || "unknown")
            });
        }
        items = clean;
        if (clean.length > 0) {
            statUris(clean.map(function(entry) { return entry.uri; }));
        }
    }

    function extractRawList(rawInput) {
        const raw = [];
        if (!rawInput) {
            return raw;
        }
        if (typeof rawInput === "string") {
            const lines = rawInput.split(/\r?\n/);
            for (let i = 0; i < lines.length; ++i) {
                if (lines[i].trim().length > 0) {
                    raw.push(lines[i].trim());
                }
            }
            return raw;
        }
        if (rawInput.length !== undefined) {
            for (let i = 0; i < rawInput.length; ++i) {
                raw.push(String(rawInput[i]));
            }
            return raw;
        }
        raw.push(String(rawInput));
        return raw;
    }

    function addUrls(rawInput) {
        const rawList = extractRawList(rawInput);
        if (rawList.length === 0) {
            return 0;
        }
        const next = items.slice();
        const existing = {};
        for (let i = 0; i < next.length; ++i) {
            existing[next[i].uri] = true;
        }
        const addedUris = [];
        for (let i = 0; i < rawList.length && next.length < 20; ++i) {
            const entry = normalizeUriAndPath(rawList[i]);
            if (!entry || existing[entry.uri]) {
                continue;
            }
            existing[entry.uri] = true;
            next.push(entry);
            addedUris.push(entry.uri);
        }
        if (addedUris.length === 0) {
            return 0;
        }
        items = next;
        saveSerialized();
        statUris(addedUris);
        showStatus(i18n("Added %1 file(s)", addedUris.length));
        return addedUris.length;
    }

    function statUris(uriList) {
        if (!uriList || uriList.length === 0) {
            return;
        }
        const seq = ++reqSeq;
        let base = "python3 -B " + shQuote(probePath) + " --stat";
        for (let i = 0; i < uriList.length; ++i) {
            base += " " + shQuote(uriList[i]);
        }
        const cmd = CommandSlots.acquire(base, "stat");
        pendingCommands.set(cmd, { kind: "stat", seq: seq });
        shelfEngine.connectSource(cmd);
    }

    function mergeStatMetadata(files) {
        const byUri = {};
        for (let i = 0; i < files.length; ++i) {
            const f = files[i];
            if (f && f.uri) {
                byUri[String(f.uri)] = f;
            }
        }
        let changed = false;
        const updated = [];
        for (let i = 0; i < items.length; ++i) {
            const cur = items[i];
            const info = byUri[cur.uri];
            if (info) {
                changed = true;
                updated.push({
                    uri: cur.uri,
                    path: String(info.path || cur.path),
                    name: String(info.name || cur.name),
                    parentName: String(info.parentName || cur.parentName),
                    sizeText: String(info.sizeText || ""),
                    isDir: info.isDir === true,
                    isImage: info.isImage === true,
                    iconName: String(info.iconName || cur.iconName || "unknown")
                });
            } else {
                updated.push(cur);
            }
        }
        if (changed) {
            items = updated;
            saveSerialized();
        }
    }

    function removeAt(idx) {
        if (idx < 0 || idx >= items.length) {
            return;
        }
        const next = items.slice();
        next.splice(idx, 1);
        items = next;
        saveSerialized();
    }

    function clearAll() {
        if (items.length === 0) {
            return;
        }
        items = [];
        saveSerialized();
    }

    function openItem(item) {
        if (!item || !item.path) {
            return;
        }
        runCommandRequested("xdg-open " + shQuote(item.path));
    }

    function revealItem(item) {
        if (!item || !item.path) {
            return;
        }
        runCommandRequested("dolphin --select " + shQuote(item.path));
    }

    function copyItemPath(item) {
        if (!item || !item.path) {
            return;
        }
        const seq = ++reqSeq;
        const cmd = CommandSlots.acquire("python3 -B " + shQuote(probePath) + " --copy " + shQuote(item.path), "copy");
        pendingCommands.set(cmd, { kind: "copy", seq: seq });
        shelfEngine.connectSource(cmd);
    }

    function allUris() {
        const list = [];
        for (let i = 0; i < items.length; ++i) {
            if (items[i] && items[i].uri) {
                list.push(items[i].uri);
            }
        }
        return list;
    }
}

