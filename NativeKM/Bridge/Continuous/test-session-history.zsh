#!/bin/zsh -f
# No access to system logs or processes. Only the date conversion uses the local clock.
set -eu -o pipefail
base="${0:A:h}"
source "$base/vendor-recovery.zsh"
source "$base/recovery-controller.zsh"

# Validate conversion under a non-UTC local timezone without calling ps.
ps() {
  [[ "$TZ" == UTC0 && "$LC_ALL" == C && "$1" == -p && "$3" == -o && "$4" == lstart= ]] || return 1
  case "$2" in
    41|42)
      case "${scenario:-normal}.$2.${checks:-0}" in
        padded.41.*) print -r -- $'  Mon\tDec  21 07:00:00 2026  '; return 0 ;;
        badMain.41.1) print 'PrivateCanary'; return 0 ;;
        badDaemon.42.1) print 'Mon Dec 21 08:00:00 2026'; print ''; return 0 ;;
        failedAfter.42.2) print -u2 'PrivateCanary'; return 1 ;;
        mismatch.41.2) print 'Tue Dec 21 07:00:00 2026'; return 0 ;;
      esac
      if [[ "$2" == 41 ]]; then print 'Mon Dec 21 07:00:00 2026'
      else print 'Mon Dec 21 08:00:00 2026'; fi ;;
    43) print 'Thu Dec  3 09:00:00 2026' ;;
    44) print 'not a timestamp' ;;
    45) print 'Mon Dec 21 08:00:00 2026 extra' ;;
    47) return 0 ;;
    48) print 'Tue Feb 31 00:00:00 2026' ;;
    49) print 'Tue Dec 22 29:00:00 2026' ;;
    50) print ' Thu Dec 3 09:00:00 2026  ' ;;
    51) print 'Thu Dec  3 09:00:00 2026'; print 'PrivateCanary' ;;
    *) return 1 ;;
  esac
}
[[ "$(TZ=Asia/Taipei vendor_birth_utc 43)" == "2026-12-03 09:00:00" ]]
[[ "$(vendor_birth_utc 50)" == "2026-12-03 09:00:00" ]]
for bad reason in 44 unexpectedFormat 45 unexpectedFormat 46 psFailed 47 empty 48 calendarMismatch 49 dateRejected 51 multipleRows unknown invalidPID 0 invalidPID; do
  if got=$(vendor_birth_utc "$bad" 2>&1); then exit 1; fi
  [[ "$got" == "$reason" ]] || { print -u2 "FAIL birth fixture $bad"; exit 1; }
done

recovery_lock() { return 0; }
recovery_device() { print device; }
recovery_main() { print 41; }
vendor_owner() { print 42; }
recovery_guard() {
  (( ++checks ))
  [[ "$1" == device && "$2" == 41 && "$3" == 42 ]] || return 1
  [[ "$scenario" != replaced || $checks == 1 ]]
}
# Fail if the passive path reaches any intervention function.
recovery_since() { return 1; }
recovery_consent() { exit 90; }
recovery_quit() { exit 91; }
recovery_open() { exit 92; }
vendor_log_state() { return 1; }
observation_clock() { print '2026-12-22 14:09:50.500|2026-12-22 14:10:00.500'; }
event() { print -r -- "$1 Df GoBridgeDemonU3[${2}:abc] (OTiTransfer) $3"; }
session() {
  local day="$1" id="$2"
  event "$day 08:00:00.100" "$id" '===Device opened===!'
  event "$day 08:00:04.000" "$id" 'Remote app on'
  event "$day 08:00:05.000" "$id" 'remote has login'
  event "$day 08:00:05.100" "$id" 'did login to remote'
  event "$day 08:00:06.100" "$id" 'Send alive msg done'
  event "$day 08:00:07.200" "$id" 'Send alive msg done'
}
vendor_show_log() {
  if [[ "$1" == --start ]]; then
    [[ "$6" != *"Client commandID"* && "$6" == *"Remote app on"* ]] || return 1
    print standardOnly
    return 0
  fi
  [[ "$8" == *'eventMessage == "Client commandID: A1"'* && "$8" == *'eventMessage == "Client commandID: A7"'* ]] || return 1
  [[ "$1 $2 $3 $4" == '--timezone UTC --start 2026-12-21 08:00:00+0000' ]] || return 1
  # Same PID before process birth, and different PID after process birth.
  session 2026-12-20 42
  session 2026-12-21 142
  [[ "$scenario" != missing ]] || return 0
  session 2026-12-21 42
  case "$scenario" in
    history|replaced|reuse|padded|failedAfter|mismatch) ;;
    replyA1) event '2026-12-22 14:09:50.500' 42 'Client commandID: A1' ;;
    replyA7) event '2026-12-22 14:09:59.999' 42 'Client commandID: A7' ;;
    oldReply) event '2026-12-22 14:09:50.499' 42 'Client commandID: A1' ;;
    futureReply) event '2026-12-22 14:10:00.501' 42 'Client commandID: A1' ;;
    unrelated) event '2026-12-22 14:09:59.000' 142 'Client commandID: A1'
               event '2026-12-22 14:09:59.001' 42 'Send command: A1'
               event '2026-12-22 14:09:59.002' 42 'Client commandID: A7 PrivateCanary' ;;
    replyLost|replyReset|dataError|replyFresh)
      event '2026-12-22 14:09:58.000' 42 'Client commandID: A1'
      case "$scenario" in
        replyLost) event '2026-12-22 14:09:58.001' 42 'Remote device off' ;;
        replyReset) event '2026-12-22 14:09:58.001' 42 '===Device opened===!' ;;
        dataError) event '2026-12-22 14:09:58.001' 42 'error from asynchronous data read (test)' ;;
        replyFresh) event '2026-12-22 14:09:58.001' 42 'Send alive msg done'
                    event '2026-12-22 14:09:59.001' 42 'Send alive msg done' ;;
      esac ;;
    failedLog) return 1 ;;
    fresh|error|future|outOfOrder)
      event '2026-12-22 14:09:50.500' 42 'Send alive msg done'
      event '2026-12-22 14:09:51.000' 42 'Send alive msg done'
      if [[ "$scenario" == error ]]; then event '2026-12-22 14:09:51.001' 42 'error from asynchronous alive message write'; fi
      if [[ "$scenario" == future ]]; then event '2026-12-22 14:10:00.501' 42 'Send alive msg done'; fi
      if [[ "$scenario" == outOfOrder ]]; then event '2026-12-22 14:09:45.500' 42 'Send alive msg done'; fi ;;
    malformed) event 'invalid time' 42 'Device closed' ;;
    duplicate) event '2026-12-22 14:09:55.100' 42 'Send alive msg done'
               event '2026-12-22 14:09:55.100' 42 'Send alive msg done' ;;
    single) event '2026-12-22 14:09:55.100' 42 'Send alive msg done' ;;
    edge) event '2026-12-22 14:09:50.499' 42 'Send alive msg done'
          event '2026-12-22 14:09:59.999' 42 'Send alive msg done' ;;
    reopen) event '2026-12-22 11:10:00.000' 42 '===Device opened===!' ;;
    off) event '2026-12-22 13:00:00.000' 42 'Remote app off' ;;
    lost) event '2026-12-22 14:00:00.000' 42 'server is not connected! doCommand data discard' ;;
    partial) event '2026-12-22 14:00:00.001' 42 'did login to remote' ;;
    otherPID) event '2026-12-22 14:09:59.901' 142 'Device closed' ;;
    recovered) event '2026-12-21 12:00:00.001' 42 'Device closed'
               session 2026-12-22 42 ;;
    *) return 1 ;;
  esac
  print 'PrivateCanary'
}
[[ "$(vendor_events standard --start synthetic)" == standardOnly ]]
for scenario expected code in \
  replyA1 recentReplyDispatch 15 replyA7 recentReplyDispatch 15 oldReply sessionHistoryOnly 14 \
  futureReply historyUncertain 6 unrelated sessionHistoryOnly 14 replyLost disconnected 6 \
  replyReset loginUnconfirmed 6 dataError disconnected 6 replyFresh loginAndHeartbeat 0 \
  history sessionHistoryOnly 14 missing usbOnly 6 failedLog logUnavailable 6 \
  malformed historyUncertain 6 duplicate sessionHistoryOnly 14 \
  fresh loginAndHeartbeat 0 single sessionHistoryOnly 14 edge sessionHistoryOnly 14 \
  reopen loginUnconfirmed 6 off disconnected 6 lost disconnected 6 error disconnected 6 \
  future historyUncertain 6 outOfOrder historyUncertain 6 partial heartbeatUnconfirmed 6 \
  otherPID sessionHistoryOnly 14 recovered sessionHistoryOnly 14 replaced none 5; do
  checks=0
  rc=0
  result=$(recovery_run --observe-only) || rc=$?
  if [[ "$expected" == none ]]; then want=""; else want="Recovery evidence=$expected"; fi
  if [[ "$rc" != "$code" || "$result" != "$want" ]]; then
    print -u2 "FAIL $scenario code=$rc expected=$code"
    exit 1
  fi
done
for scenario detail in badMain main.before.unexpectedFormat badDaemon daemon.before.multipleRows failedAfter daemon.after.psFailed mismatch main.after.calendarMismatch; do
  checks=0 rc=0
  result=$(recovery_run --observe-only 2>&1) || rc=$?
  [[ "$rc" == 5 && "$result" == $'Recovery evidence=identityUnconfirmed\n'"Recovery birth=$detail" ]] ||
    { print -u2 "FAIL identity $scenario"; exit 1; }
done
scenario=padded checks=0 rc=0
result=$(recovery_run --observe-only 2>&1) || rc=$?
[[ "$rc" == 14 && "$result" == $'Recovery birth=main.before.spacingNormalized\nRecovery evidence=sessionHistoryOnly' ]]
# Simulate PID reuse without changing the executable name or ID.
scenario=reuse
checks=0
vendor_birth_utc() {
  if (( checks > 1 )) && [[ "$1" == 42 ]]; then print '2026-12-22 14:09:59'
  else print '2026-12-21 08:00:00'; fi
}
rc=0
result=$(recovery_run --observe-only 2>&1) || rc=$?
[[ $rc == 5 && "$result" == $'Recovery evidence=identityUnconfirmed\nRecovery birth=daemon.after.changed' ]]
print 'PASS long sessions: launch scope, history vs fresh, errors, PID reuse and read-only isolation'
