# Fedora gawk. Separate validity of the evidence from performance targets.
function check(ok) {
    if (!ok) {
        print "Invalid chat trace at line " NR > "/dev/stderr"
        exit 1
    }
}
function positive(v) {return v ~ /^[1-9][0-9]*$/}
function readText(mode,    i,k) {
    check(getline > 0 && NF==2 && $1=="CHAT_DRAIN" && positive($2) && $2<8000)
    drain[mode]=$2
    delete latency
    for (k=0;k<96;k+=32) {
        check(getline > 0 && NF==34 && $1=="CHAT_TEXT" && $2~/^[0-9]+$/ && $2+0==k)
        for (i=3;i<=NF;i++) {
            check(positive($i))
            latency[k+i-2]=$i+0
        }
    }
    asort(latency)
    text95[mode]=latency[92]
    textMax[mode]=latency[96]
}
function readTrial(api, mode,   count,pss,first,last,elapsed,i,n,peak,p95) {
    check(getline > 0 && $0 == "CHAT_RUN " api " " mode)
    check(getline > 0 && NF==6 && $1=="CHAT_SWAPS" && $2==api && positive($3) &&
          positive($4) && $5~/^[0-9]+$/ && $6~/^[0-9]+$/)
    count=$3; pss=$4; first=$5; last=$6
    check(count>=100 && count<2048)
    elapsed=first+last
    delete sample
    while (n<count) {
        check(getline > 0 && $1=="CHAT_US" && $2~/^[0-9]+$/ && $2+0==n &&
              NF>=3 && NF<=34)
        for (i=3;i<=NF;i++) {
            check(positive($i))
            sample[++n]=$i+0
            elapsed+=$i
        }
    }
    check(n==count && elapsed>=7997000 && elapsed<=9000000)
    check(getline > 0 && NF==8 && $1=="CHAT_RESULT" && $2=="192" &&
          $3==(mode=="static" ? "0" : "128") && $4=="60" && $5=="52" &&
          $6=="02137c126118edada52a2629eaa5698f" && $7=="640" && $8=="720")
    asort(sample)
    peak=sample[n]
    if (first>peak) peak=first
    if (last>peak) peak=last
    p95=sample[int((95*n+99)/100)]
    printf "%s n=%d p50=%.3f p95=%.3f p99=%.3f max=%.3f ms PSS=%.2f MiB",
        (order!="" ? mode : api " " mode),n,sample[int((50*n+99)/100)]/1000,p95/1000,
        sample[int((99*n+99)/100)]/1000,peak/1000,pss/1024
    if (order!="") {
        if (mode!="static") readText(mode)
        times[mode]=p95
        worst[mode]=peak
        memory[mode]=pss
        if (mode!="static") printf " text95=%.3f textMax=%.3f ms drain=%d ms",text95[mode]/1000,textMax[mode]/1000,drain[mode]
        print ""
        return
    }
    if (mode=="static") base=p95
    else printf " delta=%+.2f%%",100*(p95/base-1)
    if (peak>250000 || pss>61440 || p95>base*1.1) printf " OVER_TARGET"
    print ""
}
BEGIN {
    check(getline > 0 && $0=="CHAT_STACK wayland 6.7.6 6.7.6 6.7.6 6.10.3")
    if (order!="") {
        check(order=="ab" || order=="ba")
        check(getline > 0 && $0=="CHAT_ORDER " order)
        readTrial("software",order=="ab" ? "immediate" : "framed")
        readTrial("software","static")
        readTrial("software",order=="ab" ? "framed" : "immediate")
        check(getline > 0 && $0=="CHAT_END")
        check(getline == 0)
        ok=1
        for (m in times) {
            if (worst[m]>250000 || memory[m]>61440 || textMax[m]>250000) ok=0
        }
        if (times["framed"]>times["static"]*1.1) ok=0
        printf "%s immediate/static=%+.2f%% framed/static=%+.2f%% framed/immediate=%+.2f%% %s\n",order,
            100*(times["immediate"]/times["static"]-1),100*(times["framed"]/times["static"]-1),
            100*(times["framed"]/times["immediate"]-1),ok?"WITHIN_TARGET":"OVER_TARGET"
        if (gate && !ok) exit 2
        exit 0
    }
    readTrial("opengl","static")
    readTrial("opengl","stream")
    readTrial("software","static")
    readTrial("software","stream")
    check(getline > 0 && $0=="CHAT_END")
    check(getline == 0)
}
