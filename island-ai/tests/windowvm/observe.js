// Guest-only cross-check of the Wayland client PID supplied by KWin.
function report(w, state) {
    if (w.normalWindow && w.pid > 0) {
        callDBus("org.example.IslandProbe", "/Probe", "org.example.IslandProbe",
                 "Observe", String(w.pid), state)
    }
}
workspace.windowAdded.connect(w => report(w, "added"))
workspace.windowRemoved.connect(w => report(w, "removed"))
