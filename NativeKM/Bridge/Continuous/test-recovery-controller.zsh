#!/bin/zsh -f
# Entirely synthetic. No user-session, process, log-store or device adapter is loaded.
set -eu -o pipefail
base="${0:A:h}"
source "$base/recovery-controller.zsh"
source "$base/vendor-recovery.zsh"
fake_trace() {
  print '2026-12-22 13:31:06.667 Df GoBridgeDemonU3[42:a] (OTiTransfer) ===Device opened===!'
  print '2026-12-22 13:31:11.670 Df GoBridgeDemonU3[42:a] (OTiTransfer) wait to recv alive msg'
  print '2026-12-22 13:31:11.713 Df GoBridgeDemonU3[42:b] (OTiTransfer) Send alive msg'
  print '2026-12-22 13:34:15.138 Df GoBridgeDemonU3[42:c] server is not connected! doCommand data discard'
}
classify_proof() {
  vendor_classify 42 '2026-12-22 13:30:00' '2026-12-22 13:34:10' '2026-12-22 13:34:00' proof
}
fixture=$(fake_trace | classify_proof)
[[ "$fixture" == 'firstHeartbeatStalled|2026-12-22 13:31:06.667|2026-12-22 13:31:11.670|2026-12-22 13:31:11.713' ]]
for change in 'Remote app on' 'Device closed' '===Device opened===!' 'Send alive msg' 'Send alive msg done' 'Remote is suspend' 'error from asynchronous read alive msg'; do
  value=$({ fake_trace; print "2026-12-22 13:34:16.005 Df GoBridgeDemonU3[42:a] $change"; } | classify_proof)
  [[ "$value" != firstHeartbeatStalled* ]]
done
recovery_lock() { [[ "$scenario" != locked ]]; }
recovery_since() { print initial; }
vendor_birth_utc() { print '2026-12-22 13:31:00'; }
vendor_history() {
  [[ "$1" == 42 && "$2" == "2026-12-22 13:31:00" ]] || return 1
  print firstHeartbeatStalled
}
recovery_now() { print new; }
recovery_device() {
  if [[ "$scenario" == detached && $quits == 1 ]]; then return 1; fi
  print original
}
recovery_main() {
  if [[ "$scenario" == staleMain || $opens == 0 ]]; then print 41; else print 51; fi
}
vendor_owner() {
  if [[ "$scenario" == noOwner && $opens == 1 ]]; then return 1; fi
  if [[ "$scenario" == staleDaemon || $opens == 0 ]]; then print 42; else print 52; fi
}
recovery_guard() {
  [[ "$1" == original && "$2" == "$(recovery_main)" && "$3" == "$(vendor_owner)" ]] || return 1
  if [[ "$scenario" == changed && $prompts == 1 ]]; then return 1; fi
  [[ "$scenario" != busy ]]
}
vendor_log_state() {
  if (( opens )); then
    [[ "$1" == 52 && "$2" == new ]] || return 1
    case "$scenario" in
      stalledAgain) print firstHeartbeatStalled ;;
      incomplete) print loginUnconfirmed ;;
      late) if (( SECONDS < 51 )); then print waitingFirstHeartbeat; else print loginAndHeartbeat; fi ;;
      *) print loginAndHeartbeat ;;
    esac
    return
  fi
  [[ "$1" == 42 && "$2" == initial && "$3" == proof ]] || return 1
  case "$scenario" in
    noLog) return 1 ;;
    already) print loginAndHeartbeat ;;
    unknown) print firstHeartbeatStalled ;;
    grace) print waitingFirstHeartbeat ;;
    graceRecovery) if (( SECONDS < 8 )); then print waitingFirstHeartbeat; else print loginAndHeartbeat; fi ;;
    graceStall) if (( SECONDS < 20 )); then print waitingFirstHeartbeat; else print "$fixture"; fi ;;
    reopened) if (( SECONDS >= 3 )); then print "$fixture-2"; else print "$fixture"; fi ;;
    recovered) if (( prompts )); then print loginAndHeartbeat; else print "$fixture"; fi ;;
    *) print "$fixture" ;;
  esac
}
sleep() { (( SECONDS += $1 )); }
recovery_consent() {
  (( ++prompts ))
  if [[ "$scenario" == expired ]]; then SECONDS=91; fi
  [[ "$scenario" != cancelled ]]
}
recovery_quit() {
  [[ "$1" == 41 && $prompts == 1 && $SECONDS -ge 3 ]] || return 1
  (( ++quits ))
  [[ "$scenario" != refused ]]
}
recovery_stopped() { [[ $quits == 1 && "$scenario" != hung && "$scenario" != refused ]]; }
recovery_open() { (( ++opens )); [[ "$scenario" != failedOpen ]]; }
for scenario expected prompt_count quit_count open_count in \
  observe 7 0 0 0 locked 4 0 0 0 busy 5 0 0 0 noLog 6 0 0 0 already 0 0 0 0 \
  unknown 6 0 0 0 grace 6 0 0 0 graceRecovery 0 0 0 0 graceStall 0 1 1 1 reopened 6 0 0 0 recovered 6 1 0 0 \
  changed 5 1 0 0 expired 9 1 0 0 cancelled 8 1 0 0 refused 10 1 1 0 \
  hung 11 1 1 0 detached 11 1 1 0 failedOpen 11 1 1 1 staleMain 11 1 1 1 \
  staleDaemon 11 1 1 1 noOwner 13 1 1 1 incomplete 13 1 1 1 stalledAgain 13 1 1 1 \
  late 0 1 1 1 success 0 1 1 1; do
  SECONDS=0
  prompts=0 quits=0 opens=0 rc=0 recovery_armed=0 recovery_epoch=""
  mode=--recover-once
  [[ "$scenario" != observe ]] || mode=--observe-only
  recovery_run "$mode" >/dev/null || rc=$?
  if (( recovery_armed )); then recovery_start_once || true; fi
  if [[ "$scenario" == graceStall ]]; then (( SECONDS >= 23 )); fi
  if [[ "$scenario" == graceRecovery ]]; then (( SECONDS >= 8 )); fi
  if [[ "$rc $prompts $quits $opens" != "$expected $prompt_count $quit_count $open_count" ]]; then
    print -u2 "FAIL $scenario: rc=$rc prompt=$prompts quit=$quits open=$opens"
    exit 1
  fi
done
# Simulate interruption after quit. Cleanup may launch once; a second call must be inert.
scenario=interrupted recovery_armed=1 recovery_original_device=original quits=1 opens=0
recovery_start_once
if recovery_start_once; then exit 1; fi
[[ "$opens" == 1 ]]
print 'PASS controlled recovery: identity, proof, consent, normal quit, no duplicate launch and fresh session'
