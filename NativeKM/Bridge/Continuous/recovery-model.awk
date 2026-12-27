# Offline only: elapsed_seconds, daemon_generation, usb_generation, evidence, guard.
# No live wrapper calls this model. "wouldRestart" is an observation, never a command.
BEGIN { last=-1; pending=-1; budget=1 }
function stop(reason) { print reason; done=1; exit }
{
    if (NF!=5 || $1 !~ /^[0-9]+$/ || $1<=last || $2 !~ /^[1-9][0-9]*$/ || $3 !~ /^[1-9][0-9]*$/)
        stop("stopInvalidEvidence")
    if ($5!="idleAuthorized") stop("stopGuard")
    if (NR==1) { daemon=$2; device=$3 }
    if ($3!=device) stop("stopDeviceChanged")
    if ($1>=90) stop("stopDeadline")
    last=$1
    if (awaitingNew && $2==daemon) next
    if (awaitingNew) { daemon=$2; awaitingNew=0 }
    if ($2!=daemon) stop("stopProcessChanged")
    if ($4=="loginAndHeartbeat") stop("verifyF1")
    if ($4=="firstHeartbeatStalled") {
        if (!budget) stop("stopRetryExhausted")
        if (pending<0) pending=$1
        if ($1-pending>=3) {
            print "wouldRestart"
            budget=0; awaitingNew=1
        }
    } else if ($4=="waitingFirstHeartbeat" || $4=="loginUnconfirmed" ||
               $4=="heartbeatUnconfirmed" || $4=="disconnected") {
        # Leave a remote-app-off/reopen cycle to the original driver.
        pending=-1
    } else stop("stopUnknown")
}
END { if (!done) print "unconfirmed" }
