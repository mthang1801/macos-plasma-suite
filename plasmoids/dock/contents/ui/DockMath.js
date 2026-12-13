.pragma library

function computeScale(itemCenterX, pointerX, pointerActive, baseSize, maxZoom, enabled) {
    if (!enabled || !pointerActive || baseSize <= 0 || maxZoom <= 1.0) {
        return 1.0;
    }
    var effectRadius = baseSize * 2.35;
    var dist = Math.abs(itemCenterX - pointerX);
    if (dist >= effectRadius) {
        return 1.0;
    }
    var t = Math.cos((dist / effectRadius) * (Math.PI / 2.0));
    return 1.0 + (maxZoom - 1.0) * (t * t);
}

function computeLift(scale, baseSize, popOutMode) {
    if (scale <= 1.0 || baseSize <= 0) {
        return 0.0;
    }
    var factor = popOutMode ? 0.65 : 0.28;
    return (scale - 1.0) * baseSize * factor;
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

