const TARGETS = {
    "com.macosglass.topbar": true,
    "com.macosglass.controlcenter": true,
    "com.macosglass.dock": true,
    "com.macosglass.island": true,
    "com.macosglass.notifications": true,
    "com.macosglass.visualintelligence": true
};
let updated = 0;
function applyList(ws) {
    if (!ws) return;
    for (let i = 0; i < ws.length; ++i) {
        const w = ws[i];
        if (!TARGETS[String(w.type)]) continue;
        w.currentConfigGroup = ["General"];
        w.writeConfig("glassTintMode", 0);
        try { w.reloadConfig(); } catch (e) {}
        updated += 1;
    }
}
const ps = panels();
for (let p = 0; p < ps.length; ++p) applyList(ps[p].widgets());
const ds = desktops();
for (let d = 0; d < ds.length; ++d) applyList(ds[d].widgets());
print("__AUTO_TINT__|" + updated);
