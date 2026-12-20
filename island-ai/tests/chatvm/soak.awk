# Read only sanitized CHAT_ records. Validate completeness independently
# of the performance gate, so noisy boots remain visible in the report.
function check(ok) {
    if (!ok) {
        print "Invalid soak trace at line " NR, $1, stage > "/dev/stderr"
        invalid=1
        exit 1
    }
}
function numbers(n,    k) {
    check(NF==n)
    for(k=2;k<=n;k++) check($k~/^[0-9]+$/)
}
function max(a,b) {return a>b?a:b}
BEGIN {
    check(order=="pilot" || order=="soak")
    full=order=="soak"
    cycles=full?100:2
    blocks=full?60:1
    stage="boot"
}
NR==1 {check($0=="CHAT_STACK wayland 6.7.6 6.7.6 6.7.6 6.10.3"); next}
NR==2 {
    check(NF==4 && $1=="CHAT_PLAN" && $2==order && $3==cycles && $4~/^[1-9][0-9]*$/)
    hz=$4
    next
}
NR==3 {check($0=="CHAT_LIMITS 1073741824 671088640 256"); next}
NR==4 {check($0~/^CHAT_MEMORY (smaps_rollup|status) (smaps_rollup|status)$/); next}
$1=="CHAT_STAGE" {
    check(NF==2)
    if ($2=="cycles") check(stage=="boot" && stats["boot"]==2)
    else if ($2=="control") check(stage=="cycles" && opens==cycles && stats["cycles"]==(full?10:1))
    else if ($2==order) check(stage=="control" && base>0 && block==1 && stats["control"]==1)
    else if ($2=="idle") check(stage==order && block==blocks && stats[order]>=(full?3500:11))
    else check(0)
    stage=$2
    block=0
    next
}
$1=="CHAT_STAT" {
    check(NF==9 && $2~/^[0-9]+[.][0-9]+$/ && $2>prev)
    for(k=3;k<=9;k++) check($k~/^[0-9]+$/)
    check($8>0 && $9>0 && $3>=cpu && $6>=shell && $7>=kwin)
    check(stage!="done" && !peak)
    if (stage!=order) check($5==0)
    sampledPeak=max(sampledPeak,$4)
    sampledTasks=max(sampledTasks,$5)
    if (stage=="boot") {
        if (stats["boot"]) {
            check($2-prev>=(full?59.9:2.9))
            idleBase=100*($6-shell)/hz/($2-prev)
        }
        initShell=$8; initKwin=$9
    }
    if (stage==order) {
        if (!stats[order]) { start=$2; startCPU=$3; startShell=$6; startKwin=$7 }
        else check($2-prev<=3)
        endTime=$2; endCPU=$3; endShell=$6; endKwin=$7
        # Allow the launch sample to precede the first process in the scope.
        if (stats[order]>0) check($5>0 && $4>0)
        n++
        stamp[n]=$2; used[n]=$3
        if (!left) left=1
        while (left<n && $2-stamp[left+1]>=60) left++
        if ($2-stamp[left]>=60)
            peakCPU=max(peakCPU,($3-used[left])/($2-stamp[left])/10000)
    }
    if (stage=="idle") {
        if (!stats["idle"]) idle=$2
        else {
            check($3==cpu)
            idleAfter=100*($6-shell)/hz/($2-prev)
        }
    }
    cpu=$3; shell=$6; kwin=$7; prev=$2; finalShell=$8; finalKwin=$9
    stats[stage]++
    next
}
$1=="CHAT_OPEN" {
    numbers(4)
    check(stage=="cycles" && $2==640 && $3==720 && $4>0 && ++opens<=cycles)
    maxPSS=max(maxPSS,$4)
    next
}
$1=="CHAT_SCROLL" {
    numbers(7)
    check((stage==order || stage=="control") && !scroll && $2==block+1 && $3>=100 && $3<2048)
    check($4>=7990000 && $4<=9000000 && $5>0 && $5<=$6 && $6<=$7)
    scroll=1
    if (stage=="control") base=$5
    else {
        frames+=$3; span+=$4
        worst95=max(worst95,$5); worst99=max(worst99,$6)
        if ($5>base*1.1) over++
    }
    gap=max(gap,$7)
    next
}
$1=="CHAT_BLOCK" {
    numbers(9)
    check(scroll && $2==++block && $9>0)
    scroll=0
    maxPSS=max(maxPSS,$9)
    if (stage=="control") {
        check($3>=12000 && $3<=13000 && $4+$5+$6+$7+$8==0)
        next
    }
    target=full ? 60000*block : 12000
    check($3>=target && $3<=target+1000 && $7>0 && $4>batches)
    check($6==int(($4+124)/250) && $5==64*$4-51*$6)
    batches=$4; chunks=$5; stops=$6; reply=max(reply,$7); swap=max(swap,$8)
    next
}
$1=="CHAT_PEAK" {
    numbers(3)
    check(stage=="idle" && !peak && $2>=sampledPeak && $3>=sampledTasks && $3<=256)
    peak=$2
    next
}
$0=="CHAT_END" {
    check(stage=="idle" && peak && stats["idle"]==2 && prev-idle>=(full?59.9:2.9))
    stage="done"
    next
}
{check(0)}
END {
    if(invalid) exit 1
    check(stage=="done" && !scroll && stops>0 && sampledTasks>0 && endTime-start>=(full?3598:11))
    elapsed=endTime-start
    printf "%s opens=%d chunks=%d stops=%d fps=%.2f base95=%.3f max95=%.3f max99=%.3f over=%d gap=%.3f reply=%d swap=%d\n",
        order,opens,chunks,stops,1e6*frames/span,base/1000,worst95/1000,worst99/1000,over,gap/1000,reply,swap
    printf "cpu=%.2f%% max60=%.2f%% plasma=%.2f%% kwin=%.2f%% peak=%.2fMiB ui=%.2fMiB plasma_delta=%dKiB kwin_delta=%dKiB\n",
        (endCPU-startCPU)/elapsed/10000,peakCPU,100*(endShell-startShell)/hz/elapsed,100*(endKwin-startKwin)/hz/elapsed,
        peak/1048576,maxPSS/1024,finalShell-initShell,finalKwin-initKwin
    printf "idle plasma before=%.3f%% after=%.3f%%\n",idleBase,idleAfter
    bad=(idleAfter-idleBase>0.5 || over || gap>250000 || reply>250 || swap>250 || peakCPU>25 || peak>536870912 || maxPSS>61440)
    print bad ? "OVER_TARGET" : (full ? "WITHIN_TARGET" : "PILOT_ONLY")
    if (gate && (!full || bad)) exit 2
}
