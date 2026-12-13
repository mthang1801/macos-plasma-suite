.pragma library

function computeScale(itemCenterX, pointerX, pointerActive, baseSize, maxZoom, enabled) {
    if (!enabled || !pointerActive || baseSize <= 0 || maxZoom <= 1.0) {
        return 1.0;
    }
    var effectRadius = baseSize * 2.25;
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
    var factor = popOutMode ? 0.58 : 0.22;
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
    return Math.ceil(baseSize * (maxZoom - 1.0) * 2.15);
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

