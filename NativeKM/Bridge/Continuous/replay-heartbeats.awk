# Aggregate past NativeKM trials only. Never print paths, frame bytes or original log lines.
function flush_trial() {
    if (!armed || !finished) return
    trials++
    if (pair) aligned++
    if (gap) {
        gaps++
        if (outCount==1 && inCount==1) once++
        if (outCount==0 && inCount==0) none++
        if (idle && noData && pending3 && pending4) stalled++
    } else if (tx>=0 && rx>=0) {
        second++
        if (tx-rx<=1 && rx-tx<=1) paired++
        if (rx>peak) peak=rx
        if (tx>peak) peak=tx
    }
}
FNR==1 {
    flush_trial()
    armed=finished=gap=idle=noData=pending3=pending4=pair=0
    tx=rx=outCount=inCount=-1
}
/^F1 #.* ready=true$/ { armed=1; pair=($0 ~ / status=02 03 /) }
/^pipe=3 #2 callback=/ { split($3,a,"="); tx=a[2]+0 }
/^pipe=4 #2 callback=/ { split($3,a,"="); rx=a[2]+0 }
/^pipe=3 #.*pendingSince=.*cancelRequested/ { pending3=1 }
/^pipe=4 #.*pendingSince=.*cancelRequested/ { pending4=1 }
/^pipe 2 IN .* completed=0 / { noData=1 }
/^MacRequest=idle peerRequest=unseen/ { idle=1 }
/^Final elapsedMs=/ {
    finished=1
    split($3,a,"="); outCount=a[2]+0
    split($4,a,"="); inCount=a[2]+0
}
/^Stopped: receiveGap$/ { gap=1 }
END {
    flush_trial()
    if (!trials) { print "no matching traces"; exit 1 }
    printf "trials=%d ready0203=%d receiveGap=%d once=%d none=%d bothPendingBeforeLoginNoData=%d\n",trials,aligned,gaps,once,none,stalled
    printf "otherTrialsWithSecondPair=%d withinOneMs=%d latestSecondCallbackMs=%d\n",second,paired,peak
}
