#!/bin/zsh -f
# No real process, log, USB, or clipboard operations.
set -eu -o pipefail
source "${0:A:h}/vendor-recovery.zsh"
since='2026-12-22 13:38:00'
cutoff='2026-12-22 13:38:20'
opened='===Device opened===!'
remote='remote has login'
local_login='did login to remote'
beat='Send alive msg done'
lost='server is not connected! doCommand data discard'
event() { print -r -- "2026-12-22 13:38:$1 Df GoBridgeDemonU3[$2:123abc] $3"; }
classify() { vendor_classify 42 "$since" "$cutoff" "$since"; }
attached() { event 03.295 42 "(OTiTransfer) $opened"; }
both() {
  attached
  event 12.730 42 "Remote app on"
  event 13.904 42 "$remote"
  event 13.937 42 "$local_login"
}
healthy() {
  both
  event 25.151 42 "(OTiTransfer) $beat"
  event 26.034 42 "(OTiTransfer) $beat"
}
check() {
  [[ "$1" == "$2" ]] || { print -u2 "Expected $2, got $1"; exit 1; }
}
check "$(attached | classify)" loginUnconfirmed
check "$(healthy | classify)" loginAndHeartbeat
check "$(healthy | vendor_classify 43 "$since" "$cutoff" "$since")" noOpenEvidence
check "$(healthy | vendor_classify 42 '2026-12-22 13:39:00' "$cutoff" "$since")" noOpenEvidence
check "$(healthy | vendor_classify 42 "$since" '2026-12-22 13:38:40' "$since")" heartbeatUnconfirmed
check "$({ attached; event 10 42 "$remote"; event 25 42 "$beat"; event 26 42 "$beat"; } | classify)" loginUnconfirmed
check "$({ attached; event 10 42 "$local_login"; event 25 42 "$beat"; event 26 42 "$beat"; } | classify)" loginUnconfirmed
check "$({ attached; event 11 42 "Remote app on"; event 21 42 "$beat"; event 22 42 "$beat"; event 23 42 "$remote"; event 24 42 "$local_login"; } | classify)" heartbeatUnconfirmed
check "$({ both; event 25 42 "$beat"; event 25 42 "$beat"; } | classify)" heartbeatUnconfirmed
check "$({ healthy; event 27 42 "$opened"; } | classify)" loginUnconfirmed
check "$({ attached; event 06 42 "wait to recv alive msg"; event 07 42 "Send alive msg"; } | classify)" waitingFirstHeartbeat
check "$({ attached; event 06 42 "wait to recv alive msg"; event 07 42 "Send alive msg"; } | vendor_classify 42 "$since" "$cutoff" "$cutoff")" firstHeartbeatStalled
check "$({ attached; event 06 42 "wait to recv alive msg"; event 07 42 "Send alive msg"; event 08 42 "$beat"; } | vendor_classify 42 "$since" "$cutoff" "$cutoff")" waitingFirstHeartbeat
check "$({ attached; event 10 42 "$remote"; event 13 42 "$local_login"; event 25 42 "$beat"; event 26 42 "$beat"; } | classify)" loginUnconfirmed
check "$({ healthy; event 27 42 "wait to recv alive msg"; } | classify)" waitingFirstHeartbeat
check "$({ healthy; event 27 42 "Remote app on"; } | classify)" loginUnconfirmed
for reason in "Remote app off" "error from asynchronous alive message write (e00002ed)" "error from asynchronous read alive msg (e00002ed)" "Send alive msg abort. Pipe is not ready." "Read alive msg Pipe Async error" "$lost" "USB Device removed! 1" "Device closed" "close device" "Remote is suspend" "remote has logout"; do
  check "$({ healthy; event 27 42 "$reason"; event 28 42 "$beat"; } | classify)" disconnected
done
check "$({ healthy; event 27 142 "$lost"; } | classify)" loginAndHeartbeat
check "$(print -r -- 'PrivateCanary' | classify)" noOpenEvidence

vendor_running() { return 0; }
pgrep() { print 42; }
ioreg() { print -r -- '  | "IOUserClientCreator" = "pid 42, GoBridgeDemonU3"'; }
check "$(vendor_owner)" 42
ioreg() { print -r -- '  | "IOUserClientCreator" = "pid 142, GoBridgeDemonU3"'; }
if vendor_owner >/dev/null; then exit 1; fi

# Drive the wait loop with fake time; a late USB attachment alone cannot pass.
vendor_note() { :; }
sleep() { (( SECONDS += 10 )); }
vendor_owner() {
  if [[ "$scenario" == absent ]] || (( SECONDS < 30 )); then return 1; fi
  print 42
}
vendor_log_state() {
  case "$scenario" in
    unavailable) return 1 ;;
    late) if (( SECONDS >= 50 )); then print loginAndHeartbeat; else print loginUnconfirmed; fi ;;
    *) print disconnected ;;
  esac
}
for scenario in absent unavailable late disconnected; do
  SECONDS=0
  rc=0
  verify_vendor_recovery "$since" || rc=$?
  case "$scenario" in
    absent) check "$rc" 12 ;;
    late) check "$rc" 0; (( SECONDS >= 50 )) ;;
    *) check "$rc" 13 ;;
  esac
done
print 'PASS vendor recovery: ownership, login pair, fresh heartbeats, disconnects and unavailable logs'

# Decision model only. Never call open, osascript, USB helpers or the live wrapper.
model_dir="${0:A:h}"
model() { printf '%s\n' "$@" | awk -f "$model_dir/recovery-model.awk"; }
stall='26 1 1 firstHeartbeatStalled idleAuthorized'
confirm='30 1 1 firstHeartbeatStalled idleAuthorized'
check "$(model "$stall")" unconfirmed
check "$(model "$stall" '28 1 1 loginAndHeartbeat idleAuthorized')" verifyF1
check "$(model "$stall" '27 1 1 disconnected idleAuthorized' "$confirm")" unconfirmed
check "$(model "$stall" '30 1 1 firstHeartbeatStalled busy')" stopGuard
check "$(model "$stall" '30 1 1 firstHeartbeatStalled notAuthorized')" stopGuard
check "$(model "$stall" '30 1 1 logUnavailable idleAuthorized')" stopUnknown
check "$(model "$stall" '30 2 1 firstHeartbeatStalled idleAuthorized')" stopProcessChanged
check "$(model "$stall" '30 1 2 firstHeartbeatStalled idleAuthorized')" stopDeviceChanged
check "$(model "$stall" '90 1 1 firstHeartbeatStalled idleAuthorized')" stopDeadline
check "$(model "$stall" "$stall")" stopInvalidEvidence
check "$(model "$stall" "$confirm" '31 1 1 loginAndHeartbeat idleAuthorized')" $'wouldRestart\nunconfirmed'
check "$(model "$stall" "$confirm" '60 2 1 firstHeartbeatStalled idleAuthorized')" $'wouldRestart\nstopRetryExhausted'
check "$(model "$stall" "$confirm" '40 2 1 waitingFirstHeartbeat idleAuthorized' '52 2 1 loginAndHeartbeat idleAuthorized')" $'wouldRestart\nverifyF1'
check "$(model '5 1 1 waitingFirstHeartbeat idleAuthorized' '8 1 1 disconnected idleAuthorized' '14 1 1 loginUnconfirmed idleAuthorized' '21 1 1 loginAndHeartbeat idleAuthorized')" verifyF1
print 'PASS offline recovery decisions: wait, guarded single restart, fresh process, no retry loop'
