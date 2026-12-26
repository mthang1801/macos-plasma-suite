# Track each lifetime separately. A delayed dump can arrive after the next start.
function number(token) { gsub(/[^0-9]/, "", token); return token }
function report(allowed, pid) {
    print (allowed ? "NOTE" : "FAIL"), "line=" NR, "pid=" (pid ? pid : "?"), $0
}
function seconds(clock, parts) {
    split(clock, parts, ":")
    return 3600 * parts[1] + 60 * parts[2] + parts[3]
}
# The guest journal has the helper PID and timestamp. Rehearsal has plain stderr.
function planned(id, clock,    i, elapsed) {
    for (i=1; i<=plans; ++i) {
        if (used[i]) continue
        if (!(plain && !id)) {
            if (id != owner[i]) continue
            elapsed = seconds(clock) - start[i]
            if (elapsed < 0) elapsed += 86400
            if (elapsed > 5) continue
        }
        used[i] = 1
        return 1
    }
    return 0
}
BEGIN {
    if (transports != "") {
        while ((getline action < transports) > 0) {
            split(action, fields, " ")
            owner[++plans] = fields[1]
            start[plans] = seconds(fields[2])
        }
        close(transports)
    }
    while ((getline id < kills) > 0) expected[id] = 1
    close(kills)
    if (absent != "") {
        while ((getline id < absent) > 0) gone[id] = 1
        close(absent)
    }
    # What a Plasma says of an Island whose package is not there, word for word.
    said = "error when loading applet \"com.macosglass.island\" QList(\"Error loading Applet: package com.macosglass.island does not exist.\", \"Could not find requested component: com.macosglass.island\")"
}
/A process of this unit has been killed by the OOM killer/ { report(0,0); next }
/session-failed=transport([[:space:]]|$)/ {
    id = match($0,/island-ai\[[0-9]+\]/) ? number(substr($0,RSTART,RLENGTH)) : 0
    report(planned(id,$3), id)
    next
}
# Only the contiguous systemd dump can establish the exception. A delayed
# DrKonqi copy cannot repair a truncated original.
dump {
    if (/^[[:space:]]/) {
        if (tolower($0) ~ /island/ || $0 ~ files) tainted[dump] = 1
        if (/Stack trace of thread [0-9]+:/) {
            mainThread = index($0, "Stack trace of thread " dump ":") != 0
            waited = clipboard = 0
        }
        if (mainThread && /#[0-9]+ /) {
            if (/QThread4wait|QThread::wait/) waited = 1
            if (waited && /WaylandClipboardD[012]Ev|WaylandClipboard::~WaylandClipboard/ && /libKF6GuiAddons/) clipboard = 1
            if (clipboard && / main .*plasmashell/) signature[dump] = 1
        }
        if (/ELF object binary architecture:/) { complete[dump] = 1; dump = 0 }
        next
    }
    dump = 0
}
/(Start(ing|ed)|Stopped) plasma-plasmashell\.service/ { stopping = shell = 0 }
/Stopping plasma-plasmashell\.service/ { stopping = shell }
/(Start(ing|ed)|Stopped) macos-island-ai\.service/ { killed = requested = 0 }
/macos-island-ai\.service: Sent signal SIGKILL to main process .*on client request/ {
    if (match($0, /main process [0-9]+/)) {
        pid = number(substr($0,RSTART,RLENGTH))
        if (expected[pid]) requested = pid
    }
}
{
    pid = 0
    if (match($0, /plasmashell\[[0-9]+\]/)) {
        pid = number(substr($0,RSTART,RLENGTH))
        if (shell != pid) stopping = 0
        shell = pid
    }
    # Only from the Plasma that started while the package was absent (see gone).
    if (pid in gone && $5 == "plasmashell[" pid "]:" && substr($0, index($0, $5) + length($5) + 1) == said) {
        report(1, pid)
        missing++
        next
    }
    if ($0 ~ /com\.macosglass\.island\/|error when loading applet/ || $0 ~ files) {
        report(pid && stopping == pid, pid)
        next
    }
    if ($0 !~ /dumped core|code=(dumped|killed)|Failed with result|Killing process .*[(]plasmashell[)]|KCrash: .*crashing/) {
        if (!/\.service: State /) next
        message = $0
        # A process may quote systemd in its own message.
        sub(/^([^[]*[[:space:]])?systemd\[[0-9]+\]: /, "", message)
        if (message !~ /^(plasma-plasmashell|macos-island-ai)\.service: State '[^']+' timed out([.[:space:]]|$)/) next
    }
    if (match($0, /Process [0-9]+ \(plasmashell\).*dumped core/)) {
        split(substr($0,RSTART,RLENGTH), words, " ")
        pid = words[2]
        if (/drkonqi-coredump-launcher/ && seen[pid]) next
        if (!pid || pid != stopping || seen[pid]++) { report(0,pid); next }
        dump = pid
        mainThread = 0
        incident[pid] = NR
    } else if ($0 ~ /plasma-plasmashell\.service|plasmashell\[/) {
        if (!stopping || (pid && stopping != pid)) { report(0,pid); next }
        if (/State 'stop-sigterm' timed out\. Aborting/) timeout[stopping] = 1
        else if (index($0,"Killing process " stopping " (plasmashell) with signal SIGABRT")) aborting[stopping] = 1
        else if (!/KCrash: .*crashing|code=dumped, status=6\/ABRT|Failed with result .timeout./) {
            report(0,stopping)
            next
        }
        if (!(stopping in incident)) incident[stopping] = NR
    } else if ($0 ~ /macos-island-ai\.service|[(]island-ai[)]|island-ai\[/) {
        if (requested && /code=killed, status=9\/KILL/) {
            killed = requested
            delete expected[requested]
            requested = 0
            report(1, killed)
        } else if (killed && /Failed with result .signal./) {
            report(1, killed)
            killed = 0
        } else report(0, 0)
    }
}
END {
    for (pid in incident) {
        safe = timeout[pid] && aborting[pid] && complete[pid] && signature[pid] && !tainted[pid]
        print (safe ? "NOTE" : "FAIL"), "line=" incident[pid], "pid=" pid, (safe ? "WaylandClipboard stop" : "unexplained Plasma stop")
        if (safe) count++
    }
    if (count) print "NOTE WaylandClipboard stop count=" count
    if (missing) print "NOTE package absent after the power cut count=" missing
}
