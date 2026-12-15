.pragma library

var BUILTIN_CATALOG = [
    {
        id: "bluetooth",
        kind: "builtin",
        label: "Bluetooth",
        icon: "network-bluetooth-symbolic",
        defaultSize: "pill"
    },
    {
        id: "appearance",
        kind: "builtin",
        label: "Dark / Light",
        icon: "weather-clear-night-symbolic",
        defaultSize: "circle"
    },
    {
        id: "nightlight",
        kind: "builtin",
        label: "Night Light",
        icon: "redshift-status-on-symbolic",
        defaultSize: "circle"
    },
    {
        id: "keepawake",
        kind: "builtin",
        label: "Keep Awake",
        icon: "view-visible-symbolic",
        defaultSize: "circle"
    },
    {
        id: "micmute",
        kind: "builtin",
        label: "Mic Mute",
        icon: "microphone-sensitivity-high-symbolic",
        defaultSize: "circle"
    },
    {
        id: "powerprofile",
        kind: "builtin",
        label: "Power Mode",
        icon: "speedometer-symbolic",
        defaultSize: "circle"
    },
    {
        id: "screenshot",
        kind: "builtin",
        label: "Screenshot",
        icon: "camera-photo-symbolic",
        defaultSize: "circle"
    },
    {
        id: "calculator",
        kind: "builtin",
        label: "Calculator",
        icon: "accessories-calculator",
        defaultSize: "circle"
    },
    {
        id: "settings",
        kind: "builtin",
        label: "Settings",
        icon: "settings-configure-symbolic",
        defaultSize: "circle"
    },
    {
        id: "lock",
        kind: "builtin",
        label: "Lock Screen",
        icon: "system-lock-screen-symbolic",
        defaultSize: "circle"
    },
    {
        id: "battery",
        kind: "builtin",
        label: "Battery",
        icon: "battery-100-symbolic",
        defaultSize: "circle"
    },
    {
        id: "overview",
        kind: "builtin",
        label: "Mission Control",
        icon: "virtual-desktops-symbolic",
        defaultSize: "circle"
    }
];

function cloneEntry(entry) {
    return {
        id: String(entry.id || ""),
        kind: String(entry.kind || "builtin"),
        label: String(entry.label || ""),
        icon: String(entry.icon || "applications-system-symbolic"),
        size: entry.size === "pill" ? "pill" : "circle",
        command: String(entry.command || "")
    };
}

function findBuiltinDef(id) {
    for (var i = 0; i < BUILTIN_CATALOG.length; ++i) {
        if (BUILTIN_CATALOG[i].id === id) {
            return BUILTIN_CATALOG[i];
        }
    }
    return null;
}

function defaultControls() {
    var list = [];
    for (var i = 0; i < BUILTIN_CATALOG.length; ++i) {
        var def = BUILTIN_CATALOG[i];
        if (def.id === "overview") {
            continue;
        }
        list.push({
            id: def.id,
            kind: "builtin",
            label: def.label,
            icon: def.icon,
            size: def.defaultSize,
            command: ""
        });
    }
    return list;
}

function parseControls(jsonStr) {
    var trimmed = String(jsonStr || "").trim();
    if (trimmed.length === 0) {
        return defaultControls();
    }
    try {
        var parsed = JSON.parse(trimmed);
        if (!Array.isArray(parsed) || parsed.length === 0) {
            return defaultControls();
        }
        var out = [];
        for (var i = 0; i < parsed.length; ++i) {
            var item = parsed[i];
            if (!item || typeof item !== "object" || !item.id) {
                continue;
            }
            if (item.kind === "custom") {
                out.push(cloneEntry(item));
            } else {
                var rawId = String(item.id);
                var lookupId = (rawId === "darkmode") ? "appearance" : rawId;
                var def = findBuiltinDef(lookupId);
                if (def) {
                    out.push({
                        id: def.id,
                        kind: "builtin",
                        label: def.label,
                        icon: def.icon,
                        size: item.size === "pill" ? "pill" : (item.size === "circle" ? "circle" : def.defaultSize),
                        command: ""
                    });
                }
            }
        }
        return out.length > 0 ? out : defaultControls();
    } catch (e) {
        return defaultControls();
    }
}

function serializeControls(list) {
    if (!Array.isArray(list) || list.length === 0) {
        return "";
    }
    var cleaned = [];
    for (var i = 0; i < list.length; ++i) {
        var c = list[i];
        if (!c || !c.id) {
            continue;
        }
        cleaned.push(cloneEntry(c));
    }
    return JSON.stringify(cleaned);
}

function availableAddons(currentList) {
    var used = {};
    for (var i = 0; i < currentList.length; ++i) {
        if (currentList[i] && currentList[i].kind !== "custom") {
            used[currentList[i].id] = true;
        }
    }
    var addons = [];
    for (var j = 0; j < BUILTIN_CATALOG.length; ++j) {
        var def = BUILTIN_CATALOG[j];
        if (!used[def.id]) {
            addons.push({
                id: def.id,
                kind: "builtin",
                label: def.label,
                icon: def.icon,
                size: def.defaultSize,
                command: ""
            });
        }
    }
    return addons;
}

function packIntoRows(list, maxCols) {
    var cols = maxCols > 0 ? maxCols : 4;
    var rows = [];
    var currentRow = [];
    var currentUnits = 0;

    for (var i = 0; i < list.length; ++i) {
        var entry = list[i];
        var span = (entry && entry.size === "pill") ? 2 : 1;
        if (currentUnits + span > cols && currentRow.length > 0) {
            rows.push(currentRow);
            currentRow = [];
            currentUnits = 0;
        }
        currentRow.push({
            index: i,
            entry: entry,
            span: span
        });
        currentUnits += span;
        if (currentUnits >= cols) {
            rows.push(currentRow);
            currentRow = [];
            currentUnits = 0;
        }
    }
    if (currentRow.length > 0) {
        rows.push(currentRow);
    }
    return rows;
}

