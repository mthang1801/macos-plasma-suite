# Input is one sanitized guest run. Use only intervals wholly within a state.
BEGIN { split("idle media privacy timer shelf live", phases) }
function reject(reason) {
    print "Invalid Island measurement: " reason > "/dev/stderr"
    bad = 1
    exit 1
}
function stats(values,    sorted,n) {
    n = asort(values, sorted, "@val_num_asc")
    return sprintf("%.2f,%.2f,%.2f,%.2f", sorted[int((50*n+99)/100)],
        sorted[int((95*n+99)/100)], sorted[int((99*n+99)/100)], sorted[n])
}
$1 == "ISLAND_VM" {
    if (++runs != 1 || NF != 7 || ($6 != "quick" && $6 != "full") ||
        !((($2 == "low" || $2 == "low-swap") && $3 == 2048) || ($2 == "reduced" && $3 == 3072) ||
          ($2 == "standard" && $3 == 4096) || ($2 == "normal" && $3 == 8192)) ||
        ($7 != "default" && $7 != "software")) reject("run metadata")
    release = $5
    backend = $7
    cycles = ($6 == "full" ? 20 : 1)
    wantSwap = ($2 == "low-swap")
}
$1 == "ISLAND_TRIAL" {
    render = ($4 == "render1")
    if (render && $3 != "original") reject("rendering requires original")
    if (!runs || trial || desktop || (NF != 3 && !(NF == 4 && ($4 == "stages1" || render))))
        reject("trial metadata")
    staged = (NF == 4)
    if ($3 !~ /^(original|lazy)$/ && !(staged && $3 ~ /^(shell|solid|noshadow|deferred|reserved)$/))
        reject("unknown variant")
    shellOnly = ($3 == "shell")
    for (j=2; j<=6; j++) if (phases[j] == $2) {
        offset = j-2
        trial = 1
    }
    if (!trial) reject("unknown first tab")
}
$1 == "ISLAND_SWAP" {
    if (!wantSwap || swapSeen || NF != 4 || $2 != 1048572 || $3 !~ /^[0-9]+$/ || $3 > $2 || $4 != 150)
        reject("unexpected swap device")
    swapSeen = 1
}
$1 == "ISLAND_STAGE" && $2 == "desktop" {
    if (desktop || $3 != "wayland" || $4 != "1") reject("desktop")
    desktop = 1
    plasma = $6
}
$1 == "ISLAND_STACK" {
    if (!render || !desktop || waitSeen || stack || NF != 6 || "Fedora-" $2 != release ||
        $3 != plasma || $4 != plasma || $5 != plasma || $6 !~ /^6[.][0-9]+[.][0-9]+$/)
        reject("guest stack")
    if ($2 == 43 && plasma == "6.7.6" && $6 == "6.10.3") group = "target"
    else if ($2 == 45 && plasma == "6.8.1" && $6 == "6.11.2") group = "control"
    else reject("unexpected desktop version")
    stack = $6
}
$1 == "ISLAND_HEALTH" {
    if (group != "target" || health || waitSeen ||
        $0 != "ISLAND_HEALTH ext4 enforcing dbus logind sddm kwin 1.26.0") reject("target health")
    health = 1
}
$1 == "ISLAND_STAGE" && $2 == "bootwait" && staged {
    if (group == "target" && !health) reject("missing target health")
    if (!desktop || waitSeen || NF != 3 || $3 !~ /^[0-9]+$/) reject("boot wait")
    waitSeen = 1
}
$1 == "ISLAND_PID" {
    if (render && !stack) reject("missing stack")
    if (staged && !waitSeen) reject("missing boot wait")
    if (wantSwap && !swapSeen) reject("missing guest swap device")
    if (hz || NF != 3 || $2 !~ /^[1-9][0-9]*$/ || $3 !~ /^[1-9][0-9]*$/) reject("process changed")
    hz = $3
}
$1 == "ISLAND_STATE" {
    if (!desktop || !hz || pending || ended || NF != 3 || $2 !~ /^[0-9]+$/ || $2*1000 <= start)
        reject("unexpected transition")
    expected = (states == 0 ? "idle" : phases[2+(offset+states-1)%5])
    if ($3 != expected) reject("state order")
    phase = $3
    pending = (phase != "idle")
    start = $2*1000
    states++
    frames = timed = measured = elapsed = 0
    delete swaps
}
$1 == "ISLAND_FRAMES" {
    if (!pending || frames || $2 != phase || NF < 4 || NF > 129) reject("missing or invalid frame trace")
    for (j=3; j<=NF; j++) {
        if ($j !~ /^[0-9]+$/) reject("invalid frame timing")
        elapsed += $j
        swaps[elapsed] = 1
        if (j == 3) first[phase][++opens[phase]] = $j
        else gap[phase][++gaps[phase]] = $j
    }
    frames = 1
}
$1 == "ISLAND_TIMING" {
    if (!staged || !pending || !frames || timed || $2 != phase || NF != 8) reject("stage order")
    for (j=3; j<=8; j++) {
        if (shellOnly && j == 6) {
            if ($j != "-") reject("shell cannot report content")
        } else if ($j !~ /^[0-9]+$/) reject("stage value")
    }
    if ($3 > $4 || $4 > $5 || $5 > $7 || $3 > first[phase][opens[phase]] ||
        (!shellOnly && ($5 > $6 || !($6 in swaps))))
        reject("inconsistent stages")
    timed = 1
    lastStage = ($7 > elapsed ? $7 : elapsed)
    stages[states] = (states == 2 ? "cold" : "warm") "," phase "," $3 "," $4 "," $5 "," first[phase][opens[phase]] "," $6 "," $7 "," $8
}
# Monotonic microseconds from the VM-only direct Qt signal probe.
$1 == "ISLAND_RENDER" {
    sameThread = (NF == 15 && $15 == "inline" && $4 == "software")
    if (!render || !pending || !timed || measured || $2 != phase || $3 != stack || (NF != 14 && !sameThread))
        reject("render record")
    if (($4 != "software" && $4 != "opengl" && $4 != "vulkan") ||
        (backend == "software" && $4 != backend) || (api && api != $4)) reject("graphics API")
    api = $4
    for (j=5; j<=14; j++) {
        # A reused surface or scene graph need not emit a new creation event.
        if ($j == -1 && ((states > 2 && (j==5 || j==8)) || (api=="software" && j==8))) continue
        if ($j !~ /^[0-9]+$/) reject("render timestamp")
        if (sameThread && j == 14) {
            if ($14 < $12 || $14 > $13) reject("inline order")
        } else if (j>=10 && $j < $(j-1)) reject("render order")
    }
    skew = $14 - 1000 * first[phase][opens[phase]]
    if ($5 > $9 || $6 > $9 || $7 > $9 || $8 > $9 || skew < -2000 || skew > 2000)
        reject("inconsistent render timestamps")
    measured = 1
    native[states] = (states == 2 ? "cold" : "warm") "," phase "," group "," api "," $5 "," $6 "," $7 "," $8 "," $9 "," ($10-$9) "," ($11-$10) "," ($12-$11) "," (sameThread ? "-,-" : ($13-$12) "," ($14-$13)) "," ($14-$12)
}
$1 == "ISLAND_SEEN" {
    if (render && !measured) reject("missing rendering")
    if (staged && (!timed || $2-start/1000 < lastStage)) reject("incomplete stages")
    if (!pending || !frames || phase != $3 || $2 !~ /^[0-9]+$/ || $2*1000 <= start)
        reject("unexpected confirmation")
    pending = 0
}
$1 == "ISLAND_SAMPLE" && phase && !ended {
    if (NF != (trial ? 6 : 4) || $2 !~ /^[0-9]+$/ || $3 !~ /^[0-9]+$/ || $4 !~ /^[1-9][0-9]*$/)
        reject("missing process counters")
    if (trial) {
        if ($5 !~ /^[0-9]+$/ || $6 !~ /^[0-9]+([.][0-9]+)?$/ || $6 > 100)
            reject("memory pressure")
        if (!(phase in available) || $5 < available[phase]) available[phase] = $5
        if ($6 > pressure[phase]) pressure[phase] = $6
    }
    if ($2 < start) reject("out-of-order sample")
    if (prev) {
        dt = $2-prev
        if (dt <= 0 || dt > 2000000 || $3 < ticks) reject("counter reset or sampling gap")
    }
    if (prev >= start) {
        i = ++count[phase]
        cpu[phase][i] = 100000000*($3-ticks)/(hz*dt)
        pss[phase][i] = $4/1024
    }
    prev = $2
    ticks = $3
}
$1 == "ISLAND_FAIL" { reject("guest failure") }
$1 == "ISLAND_END" {
    if (pending || NF != 2 || $2 !~ /^[0-9]+$/ || $2*1000 <= prev) reject("invalid end time")
    ended++
}
END {
    if (bad) exit 1
    if (runs != 1 || ended != 1 || pending || states != 1+5*cycles) reject("incomplete run")
    for (i=1; i<=6; i++)
        if (count[phases[i]] < (i == 1 ? (cycles==1 ? 9 : 570) : 4*cycles)) reject("insufficient samples")
    print "state,n,cpu_p50,cpu_p95,cpu_p99,cpu_peak,pss_mib_p50,pss_mib_p95,pss_mib_p99,pss_mib_peak"
    for (i=1; i<=6; i++) {
        phase = phases[i]
        print phase "," count[phase] "," stats(cpu[phase]) "," stats(pss[phase])
    }
    print "tab,opens,first_ms_p50,first_ms_p95,first_ms_p99,first_ms_peak,gaps,gap_ms_p50,gap_ms_p95,gap_ms_p99,gap_ms_peak"
    for (i=2; i<=6; i++) {
        phase = phases[i]
        print phase "," opens[phase] "," stats(first[phase]) "," gaps[phase] "," stats(gap[phase])
    }
    if (trial) {
        print "state,available_mib_min,psi_full_avg10_max_pct"
        for (i=1; i<=6; i++) {
            phase = phases[i]
            printf "%s,%.2f,%.2f\n", phase, available[phase]/1024, pressure[phase]
        }
    }
    if (staged) {
        print "opening,tab,visible_ms,return_ms,expand_ms,first_ms,content_ms,settled_ms,height_changes"
        for (i=2; i<=states; i++) print stages[i]
    }
    if (render) {
        print "opening,tab,group,api,surface_us,show_us,expose_us,graph_us,sync_start_us,sync_us,pre_render_us,render_us,to_swap_us,delivery_us,render_end_to_qml_us"
        for (i=2; i<=states; i++) print native[i]
    }
}
