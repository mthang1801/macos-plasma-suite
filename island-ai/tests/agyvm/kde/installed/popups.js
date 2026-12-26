// Watch new windows from before the send until the picture.
function report(event) {
    callDBus("com.macosglass.IslandTrial", "/Driver", "com.macosglass.IslandTrial", "Observe", event)
}
function inspect(w) {
    if (w.notification || w.criticalNotification)
        report("popup")
    else if (typeof w.notification !== "boolean")
        report("unsupported")
}
workspace.windowAdded.connect(inspect)
workspace.windowList().forEach(inspect)
report("ready")
