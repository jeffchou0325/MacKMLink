#!/bin/zsh -f
# Synthetic clock, process identity, USB owner and log. No live entry point.
set -eu -o pipefail
base=${0:A:h}
source "$base/vendor-recovery.zsh"
source "$base/recovery-controller.zsh"
recovery_lock() { return 0; }
recovery_main() { print 41; }
vendor_owner() { print 42; }
recovery_device() { print original; }
recovery_guard() {
  (( ++guards ))
  [[ "$1 $2 $3" == 'original 41 42' ]] || return 1
  [[ "$scenario" != replaced || $guards == 1 ]]
}
vendor_birth_utc() {
  if [[ "$scenario.$2.$3" == reuse.after.daemon ]]; then print '2026-12-22 00:00:01'
  else print '2026-12-21 01:00:00'; fi
}
recovery_since() { exit 90; }
recovery_consent() { exit 91; }
recovery_quit() { exit 92; }
recovery_open() { exit 93; }
vendor_history() { exit 94; }
sleep() {
  [[ "$1" == 60 && "$slept" == 0 && "$scenario" != interrupt ]] || return 1
  slept=1
}
observation_clock() {
  if [[ "${1:-}" == 60 ]]; then print '2026-12-22 00:00:30.500|2026-12-21 23:59:30.500'
  elif [[ "$scenario" == skew ]]; then print '2026-12-22 00:00:19.000|2026-12-22 00:00:29.000'
  else print '2026-12-22 00:00:20.501|2026-12-22 00:00:30.501'; fi
}
vendor_show_log() {
  [[ "$slept" == 1 && "$guards" == 2 && "$1 $2 $3 $4" == '--timezone UTC --start 2026-12-21 23:59:30+0000' ]] || return 1
  [[ "$8" == *"THMFileManager onHotkeySwitch"* && "$8" != *"Hotkey ="* ]] || return 1
  # Reconstruct event classes only; no original user log lines.
  if [[ "$scenario" == replay ]]; then
    local entry
    for entry in "${events[@]}"; do
      print -r -- "2026-12-22 00:00:00.500 Df GoBridgeDemonU3[42:a] $entry"
    done
    return 0
  fi
  [[ "$scenario" != idle ]] || return 0
  print '2026-12-21 23:59:30.499 Df GoBridgeDemonU3[42:a] THMFileManager onHotkeySwitch'
  print '2026-12-21 23:59:30.500 Df GoBridgeDemonU3[42:a] THMFileManager onHotkeySwitch'
  print '2026-12-22 00:00:00.000 Df GoBridgeDemonU3[42:a] Switch state = 2'
  print '2026-12-22 00:00:01.000 Df U3MacKMLink[41:a] receiveSwitchToRemoteXML direction=-1'
  print '2026-12-22 00:00:02.000 Df GoBridgeDemonU3[42:a] Client commandID: A1'
  print '2026-12-22 00:00:03.000 Df GoBridgeDemonU3[42:a] server is not connected! doCommand data discard'
  print '2026-12-22 00:00:04.000 Df GoBridgeDemonU3[42:a] (OTiTransfer) Remote app off'
  print '2026-12-22 00:00:05.000 Df GoBridgeDemonU3[42:a] (OTiTransfer) ===Device opened===!'
  print '2026-12-22 00:00:06.000 Df GoBridgeDemonU3[42:a] error from asynchronous read alive msg (test)'
  print '2026-12-22 00:00:07.000 Df GoBridgeDemonU3[420:a] THMFileManager onHotkeySwitch'
  print '2026-12-22 00:00:08.000 Df U3MacKMLink[42:a] receiveSwitchToRemoteXML direction=0'
  print '2026-12-22 00:00:09.000 Df GoBridgeDemonU3[42:a] Hotkey = PrivateCanary'
  print '2026-12-22 00:00:30.499 Df GoBridgeDemonU3[42:a] Client commandID: A7'
  print '2026-12-22 00:00:30.500 Df GoBridgeDemonU3[42:a] Client commandID: A7'
  if [[ "$scenario" == malformed ]]; then print 'bad stamp Df GoBridgeDemonU3[42:a] Client commandID: A1'; fi
  [[ "$scenario" != partial ]]
}
ready='SWITCH_OBSERVATION_READY seconds=60'
ended="$ready"$'\nSWITCH_OBSERVATION_ENDED'
for scenario expected in normal 16 idle 16 malformed 6 partial 6 replaced 5 reuse 5 interrupt 8 skew 6; do
  guards=0 slept=0 rc=0
  result=$(recovery_run --observe-switch-60s 2>&1) || rc=$?
  want="$ended"
  case "$scenario" in
    normal) want+=$'\nSwitch counts hotkey=1 state=1 xml=1 reply=2 discarded=1 offline=1 opened=1 errors=1\nSwitch window=suspectedDisconnect' ;;
    idle) want+=$'\nSwitch counts hotkey=0 state=0 xml=0 reply=0 discarded=0 offline=0 opened=0 errors=0\nSwitch window=idleUnconfirmed' ;;
    malformed|partial) want+=$'\nRecovery evidence=logUnavailable' ;;
    interrupt) want="$ready" ;;
    skew) want+=$'\nRecovery evidence=historyUncertain' ;;
    reuse) want+=$'\nRecovery evidence=identityUnconfirmed\nRecovery birth=daemon.after.changed' ;;
  esac
  if [[ "$rc" != "$expected" || "$result" != "$want" ]]; then
    print -u2 "FAIL switch scenario=$scenario code=$rc"
    exit 1
  fi
done
print 'PASS passive switch: timing, role, identity, partial logs, privacy, interruption and idle'

check_window() {
  local scenario=replay label="$1" rc=0 result guards=0 slept=0
  shift
  local -a events=("$@")
  result=$(recovery_run --observe-switch-60s 2>&1) || rc=$?
  if [[ "$rc" != 16 || "$result" != "$ended"$'\nSwitch counts '*$'\nSwitch window='"$label" ]]; then
    print -u2 "FAIL window=$label rc=$rc"
    exit 1
  fi
}
request='THMFileManager onHotkeySwitch'
reject='server is not connected! doCommand data discard'
reply='Client commandID: A1'
# 15:03 successful round trip (four events, no replies); 13:34 failed attempts.
check_window switchActivity "$request" "$request" "$request" "$request"
check_window suspectedDisconnect "$request" "$reject" "$request" "$reject"
check_window suspectedDisconnect "$reject" "$reply" "$request"
check_window suspectedDisconnect "$request" 'Remote app off'
check_window suspectedDisconnect 'error from asynchronous alive message write (test)'
check_window suspectedDisconnect "$reply" 'error from asynchronous data read (test)'
check_window suspectedDisconnect 'Send data abort. Pipe is not ready.'
check_window reopenedUnconfirmed "$request" '===Device opened===!' "$reply"
check_window replyOnly "$reply"
check_window switchActivity 'Switch state = 1' "$reply"
check_window idleUnconfirmed 'Hotkey = PrivateCanary'
print 'PASS switch window: successful and failed patterns, error priority, reopen, reply only, idle'
