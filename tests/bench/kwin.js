function isPlasma(w) {
    return w && String(w.resourceClass).indexOf("plasmashell") >= 0;
}

function logWin(w, ev) {
    if (!isPlasma(w)) {
        return;
    }
    var g = w.frameGeometry;
    var outName = w.output ? w.output.name : "none";
    var id = w.internalId !== undefined ? String(w.internalId) : "unknown";
    print(
        "KWS t=" + Date.now()
        + " event=" + ev
        + " id=" + id
        + " output=" + outName
        + " x=" + g.x
        + " y=" + g.y
        + " w=" + g.width
        + " h=" + g.height
        + " layer=" + w.layer
    );
}

function watchWindow(w) {
    if (!isPlasma(w)) {
        return;
    }
    w.outputChanged.connect(function () { logWin(w, "output"); });
    w.frameGeometryChanged.connect(function () { logWin(w, "geometry"); });
}

workspace.windowAdded.connect(function (w) {
    logWin(w, "added");
    watchWindow(w);
});

workspace.windowRemoved.connect(function (w) {
    logWin(w, "removed");
});

if (workspace.windowList) {
    var existing = workspace.windowList();
    for (var i = 0; i < existing.length; i++) {
        logWin(existing[i], "added");
        watchWindow(existing[i]);
    }
}

print("KWOUT outputs " + workspace.screens.map(function (o) {
    return o.name + "@" + o.geometry.x + "," + o.geometry.y + " " + o.geometry.width + "x" + o.geometry.height;
}).join(" | "));
