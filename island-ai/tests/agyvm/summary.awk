# One P0.5D or P0.5I run per invocation. Only the parent counters count toward totals.
function reject(reason) {
    print "Invalid load trace at line " NR ": " reason > "/dev/stderr"
    bad = 1
    exit 1
}
function number(field, name,   parts) {
    if (split(field, parts, "=") != 2 || parts[1] != name || parts[2] !~ /^[0-9]+$/) reject(name)
    return parts[2]+0
}
function dist(values,   sorted,n) {
    n=asort(values,sorted,"@val_num_asc")
    return sprintf("%.2f/%.2f/%.2f/%.2f", sorted[int((50*n+99)/100)],
        sorted[int((95*n+99)/100)], sorted[int((99*n+99)/100)], sorted[n])
}
$1!="ISLAND_ACP" || passed { reject("unknown output") }
NR==1 {
    mode=substr($2,8)
    pressure=mode ~ /^pressure-(parent|ram)$/
    if ((!pressure && $2 !~ /^mode=--(cold|load|hold)(-low)?$/) || (profile && profile!=mode)) reject("mode")
    cold=mode ~ /^cold/
    hold=mode ~ /^hold/
    stream=!cold && !hold && !pressure
    ram=mode=="pressure-ram" ? 1536 : (mode=="pressure-parent" || mode ~ /-low$/ ? 2048 : 4096)
    if ($2!=("mode=--" mode) || number($3,"ram_mib")!=ram) reject("RAM")
    next
}
NR==2 {
    pin="sha256=46f8a7a8ecf450c1beab8af0efc0de1093f910f87eb057f650952a74ded674df"
    if (hold || pressure) pin="sha256=93a2c733b736b700109b4efe9455e553fd97727d69f3dd3974cda0229b899a57"
    if ($2 !~ /^kernel=.+/ || $3!=(stream ? "synthetic-only" : pin)) reject("origin")
    next
}
NR==3 {
    available=number($2,"available_kib")
    room=number($3,"headroom_kib")
    if (!available || !room || $4 !~ /^psi_full=[0-9]+[.][0-9]+$/ || substr($4,10)+0>=5) reject("preflight")
    if ((available<1048576)!=(mode=="pressure-ram") || (room<524288)!=(mode=="pressure-parent")) reject("wrong bottleneck")
    next
}
pressure && NR==5 && $0=="ISLAND_ACP BLOCKED insufficient headroom" { passed=1; next }
pressure && (NR!=4 || $2!="group=ai") { reject("unexpected pressure result") }
$2 ~ /^sample_us=/ {
    t=number($2,"sample_us")
    cpu=number($3,"cpu_us")
    mem=number($4,"memory")
    tasks=number($5,"tasks")
    if (elapsed || t<=last || t-last>2000000 || cpu<prev || !mem || !tasks) reject("sampling")
    rates[++n]=100*(cpu-prev)/(t-last)
    if (n==60) {
        firstMinute=100*cpu/t
        if (firstMinute>25) reject("first minute CPU")
    }
    resident[n]=mem/1048576
    prev=cpu
    last=t
    next
}
$2 ~ /^handshake_us=/ {
    if (!hold || handshake || result) reject("unexpected handshake")
    handshake=number($2,"handshake_us")
    if (!handshake || handshake>15000000) reject("slow handshake")
    next
}
$2=="hold=sign-in-required" {
    if (!hold || !handshake || result++ || $3!="prompts=0" || NF!=3) reject("unexpected hold")
    next
}
$2=="cold=sign-in-required" {
    if (!cold || result++) reject("unexpected CLI")
    next
}
$2 ~ /^chunks=/ {
    if (!stream || result++ || number($2,"chunks")!=96000) reject("chunk count")
    p50=number($3,"first_us_p50")
    p95=number($4,"p95")
    p99=number($5,"p99")
    stop=number($7,"stop_us")
    if (!p50 || p50>p95 || p95>p99 || p99!=number($6,"max") || !stop) reject("latency")
    next
}
$2 ~ /^mode=/ {
    if (elapsed || $2!=(cold?"mode=cold":(hold?"mode=hold":"mode=load"))) reject("workload")
    elapsed=number($3,"elapsed_us")
    if (number($4,"samples")!=n || elapsed<=last || elapsed-last>2000000 ||
        (!cold && (n<60 || elapsed<60000000+handshake))) reject("duration")
    next
}
$2=="adopted_exit=0" { next }
$2 ~ /^drain_us=/ {
    if (drain++ || number($2,"drain_us")>3000000) reject("cleanup")
    next
}
$2 ~ /^group=/ {
    g=substr($2,7)
    if (NF!=12 || g!~/^(service|worker|ai)$/ || seen[g]++) reject("group")
    used[g]=number($3,"cpu.stat.usage_usec")
    limited[g]=number($4,"cpu.stat.nr_throttled")
    throttled[g]=number($5,"cpu.stat.throttled_usec")
    peak[g]=number($6,"memory.peak")
    threads[g]=number($7,"pids.peak")
    if (number($8,"pids.current") ||
        number($9,"memory.events.high") || number($10,"memory.events.max") ||
        number($11,"memory.events.oom") || number($12,"memory.events.oom_kill")) reject("resource event")
    if (pressure) {
        # A new cgroup may already have a memory charge. Its peak must
        # match the baseline inferred from memory.max and measured headroom.
        limitKiB=mode=="pressure-parent" ? 393216 : 1048576
        if (peak[g]!=(limitKiB-room)*1024 || used[g] || limited[g] || throttled[g] || threads[g])
            reject("activity before refusal")
    } else if (!used[g] || !peak[g] || !threads[g]) reject("inactive group")
    next
}
$2=="PASS" { passed=1; next }
{ reject("unexpected row") }
END {
    if (bad) exit 1
    if (pressure) {
        if (!passed) reject("missing refusal")
        printf "%s blocked before spawn available=%dKiB headroom=%dKiB\n",mode,available,room
        exit 0
    }
    if (!passed || !result || !elapsed || !drain || length(seen)!=3 || used["ai"]<prev) reject("incomplete")
    if (peak["ai"]>512*1048576 || threads["ai"]>256 || (!cold && 4*used["ai"]>elapsed))
        reject("over experiment budget")
    if (peak["service"]>25*1048576 || peak["worker"]>350*1048576) reject("component memory")
    if (limited["service"] || limited["ai"] || throttled["service"] || throttled["ai"]) reject("unexpected throttling")
    printf "%s %.1fms peak=%.2fMiB tasks=%d worker_throttle=%d/%.1fms", mode,
        elapsed/1000,peak["ai"]/1048576,threads["ai"],limited["worker"],throttled["worker"]/1000
    if (!cold) printf " avg_cpu=%.2f%% first60=%.2f%% cpu_pct=%s memory_MiB=%s", 100*used["ai"]/elapsed,firstMinute,dist(rates),dist(resident)
    if (stream) printf " first_us=%d/%d/%d stop_us=%d",p50,p95,p99,stop
    if (hold) printf " handshake_ms=%.1f",handshake/1000
    printf " service=%.2fMiB worker=%.2fMiB",peak["service"]/1048576,peak["worker"]/1048576
    print ""
}
