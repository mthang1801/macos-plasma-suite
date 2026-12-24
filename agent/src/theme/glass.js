const PROFILE = @PROFILE@;
const DRY_RUN = @DRY_RUN@;
const MAP = {
    "com.macosglass.topbar": PROFILE.topbar,
    "com.macosglass.controlcenter": PROFILE.controlcenter,
    "com.macosglass.dock": PROFILE.dock,
    "com.macosglass.island": PROFILE.island,
    "com.macosglass.notifications": PROFILE.notifications,
    "com.macosglass.visualintelligence": PROFILE.visualintelligence
};
let updated = 0;
const touched = [];

function applyToWidgets(list) {
    if (!list) return;
    for (let i = 0; i < list.length; ++i) {
        const w = list[i];
        const cfg = MAP[String(w.type)];
        if (!cfg) continue;
        if (!DRY_RUN) {
            w.currentConfigGroup = ["General"];
            for (const k in cfg) {
                w.writeConfig(k, cfg[k]);
            }
            try { w.reloadConfig(); } catch (e) {}
        }
        updated += 1;
        touched.push(String(w.type) + "#" + String(w.id));
    }
}

const allPanels = panels();
for (let p = 0; p < allPanels.length; ++p) {
    applyToWidgets(allPanels[p].widgets());
}
const allDesktops = desktops();
for (let d = 0; d < allDesktops.length; ++d) {
    applyToWidgets(allDesktops[d].widgets());
}
print("__SYNC_RESULT__|" + updated + "|" + touched.join(","));
