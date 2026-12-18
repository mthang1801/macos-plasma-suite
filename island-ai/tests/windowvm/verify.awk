# Replay one sanitized guest run in order. No raw journal or proof values.
function requireRow(row) {
    if (getline <= 0 || $0 != row) exit 1
}
function window(id,   pid,mem) {
    requireRow("WINDOW_DECISION 1 false")
    requireRow("WINDOW_DECISION 2 true")
    requireRow("WINDOW_DECISION 3 false")
    if (getline <= 0 || NF!=4 || $1!="WINDOW_VERIFIED" || $2!=id ||
        $3!~/^pid=[1-9][0-9]*$/ || $4!~/^pss_kib=[1-9][0-9]*$/) exit 1
    pid=substr($3,5)
    if (seen[pid]++) exit 1
    mem=substr($4,9)/1024
    readings=readings sprintf(" %.2f",mem)
}
BEGIN {
    requireRow("WINDOW_IMPORT missing")
    requireRow("WINDOW_STACK wayland 6.7.6 6.7.6 6.7.6 6.10.3")
    if (getline <= 0 || $0!~/^WINDOW_COUNT [1-9][0-9]*$/) exit 1
    requireRow("WINDOW_CATALOG true false")
    requireRow("WINDOW_MISSING denied")
    requireRow("WINDOW_MODE shared")
    window(1)
    requireRow("WINDOW_SECOND blocked=true")
    requireRow("WINDOW_MISSING denied")
    requireRow("WINDOW_MODE private")
    window(1)
    window(2)
    # The desktop control cannot use the private proof interface.
    requireRow("WINDOW_DBUS_ERROR org.freedesktop.DBus.Error.UnknownMethod")
    requireRow("WINDOW_CONTROL independent=true")
    window(3)
    window(4)
    requireRow("WINDOW_DEAD denied")
    requireRow("WINDOW_BROKEN denied")
    requireRow("WINDOW_DONE")
    requireRow("WINDOW_END")
    if (getline != 0) exit 1
    print FILENAME, "PSS MiB" readings
}
