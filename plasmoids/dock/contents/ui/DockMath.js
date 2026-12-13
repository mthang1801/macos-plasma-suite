.pragma library

function computeScale(itemCenterX, pointerX, pointerActive, baseSize, maxZoom, enabled) {
    if (!enabled || !pointerActive || baseSize <= 0 || maxZoom <= 1.0) {
        return 1.0;
    }
    var effectRadius = baseSize * 2.15;
    var dist = Math.abs(itemCenterX - pointerX);
    if (dist >= effectRadius) {
        return 1.0;
    }
    var t = Math.cos((dist / effectRadius) * (Math.PI / 2.0));
    return 1.0 + (maxZoom - 1.0) * (t * t);
}

function computeLift(scale, baseSize, popOutMode, availableHeadroom) {
    if (scale <= 1.0 || baseSize <= 0) {
        return 0.0;
    }
    var factor = popOutMode ? 0.52 : 0.36;
    var rawLift = (scale - 1.0) * baseSize * factor;
    if (availableHeadroom === undefined || availableHeadroom === null) {
        return rawLift;
    }
    return Math.max(0.0, Math.min(availableHeadroom, rawLift));
}

function maxWaveExtraWidth(baseSize, maxZoom, enabled) {
    if (!enabled || baseSize <= 0 || maxZoom <= 1.0) {
        return 0;
    }
    return Math.ceil(baseSize * (maxZoom - 1.0) * 1.85);
}

function normalizeLauncherUrl(rawUrl) {
    var str = String(rawUrl || "").trim();
    if (str.length === 0) {
        return "";
    }
    var qIdx = str.indexOf("?");
    if (qIdx !== -1) {
        str = str.slice(0, qIdx);
    }
    return str;
}

function cleanLauncherList(rawList) {
    var out = [];
    if (!rawList) {
        return out;
    }
    for (var i = 0; i < rawList.length; ++i) {
        var norm = normalizeLauncherUrl(rawList[i]);
        if (norm.length > 0 && out.indexOf(norm) === -1) {
            out.push(norm);
        }
    }
    return out;
}

function listsEqual(a, b) {
    var left = cleanLauncherList(a);
    var right = cleanLauncherList(b);
    if (left.length !== right.length) {
        return false;
    }
    for (var i = 0; i < left.length; ++i) {
        if (left[i] !== right[i]) {
            return false;
        }
    }
    return true;
}

function desktopPathToApplicationsUrl(rawUrl) {
    var str = String(rawUrl || "").trim();
    if (str.length === 0) {
        return "";
    }
    var qIdx = str.indexOf("?");
    if (qIdx !== -1) {
        str = str.slice(0, qIdx);
    }
    if (str.length === 0) {
        return "";
    }
    if (str.indexOf("applications:") === 0) {
        return str;
    }

    var wasFileUrl = str.indexOf("file://") === 0;
    var path = str;
    if (wasFileUrl) {
        path = str.slice("file://".length);
        try {
            path = decodeURIComponent(path);
        } catch (e) {}
    }

    var appsMarker = "/applications/";
    var markerIdx = path.indexOf(appsMarker);
    if (markerIdx !== -1 && path.endsWith(".desktop")) {
        var rel = path.slice(markerIdx + appsMarker.length);
        if (rel.length > 0) {
            return "applications:" + rel.replace(/\//g, "-");
        }
    }

    if (path.endsWith(".desktop")) {
        if (wasFileUrl) {
            return str;
        }
        if (str.charAt(0) === "/") {
            return "file://" + str;
        }
        return "applications:" + str;
    }

    return "";
}

function isDroppableLauncherUrl(rawUrl) {
    var str = String(rawUrl || "").trim();
    if (str.length === 0) {
        return false;
    }
    var qIdx = str.indexOf("?");
    if (qIdx !== -1) {
        str = str.slice(0, qIdx);
    }
    return str.indexOf("applications:") === 0 || str.endsWith(".desktop");
}

