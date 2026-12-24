import QtQuick
import "shared"
import "AppearanceGuard.js" as Guard

// Switches between the light and the dark theme, and gives a glass level to all widgets of the suite.
Item {
    id: appearance

    visible: false

    function helper(name) {
        return decodeURIComponent(Qt.resolvedUrl("../code/" + name).toString().replace(/^file:\/\//, ""));
    }

    function toggle() {
        change("theme", ["theme", "toggle"], "theme_switcher.py", ["toggle"]);
    }

    // Tint 0 to 3; -1, or anything else, leaves it as it is.
    function applyGlass(level, tintMode) {
        const wanted = Math.max(0, Math.min(100, Math.round(Number(level) || 0)));
        const tint = Math.round(Number(tintMode));
        const known = tintMode !== undefined && tintMode !== null && tint >= 0 && tint <= 3;
        const words = ["apply", String(wanted), String(known ? tint : -1)];
        change("glass", ["glass"].concat(words), "suite_glass_sync.py", words);
    }

    function change(kind, words, script, scriptWords) {
        Guard.request(appearance, kind, function() {
            runner.run(kind, words, helper(script), scriptWords, function() {
                Guard.end(appearance);
            });
        });
    }

    // A change of this one runs or waits.
    function isBusy() {
        return Guard.isBusy(appearance);
    }

    AgentProgram {
        id: runner
    }

    // The agent's program goes on to its end, and the next change waits for it there.
    Component.onDestruction: Guard.leave(appearance)
}
