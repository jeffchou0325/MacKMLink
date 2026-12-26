#!/bin/zsh -f
set -u
unsetopt BG_NICE
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
base=${0:A:h}
root=${base:h:h}
app="$HOME/Library/MacKMLink/U3MacKMLink.app"
tool="$base/.build/reset"
armed=0
running() { pgrep -u "$UID" -x "$1" >/dev/null; }
quiet() {
  running 'U3MacKMLink|GoBridgeDemonU3|Heartbeat30'
  [[ $? == 1 ]]
}
stop_vendor() {
  osascript -e 'tell application id "com.oti.U3MacKMLinkWithGOBridge" to quit' || return 1
  repeat 30; do
    quiet && return 0
    sleep 1
  done
  return 1
}
restore_vendor() {
  if ! running U3MacKMLink; then
    open "$app" || return 1
  fi
  repeat 35; do
    if running U3MacKMLink && running GoBridgeDemonU3 && "$tool" --check 2>/dev/null; then
      print '已確認原廠程序與 USB 接手，鍵鼠切換仍需人工確認。'
      return 0
    fi
    sleep 1
  done
  return 1
}
worker() { "$tool" --live-reset-once; }
run_trial() {
  local cue pid rc
  coproc worker
  pid=$!
  if ! read -r -p cue || [[ "$cue" != PREFLIGHT_OK ]]; then
    wait "$pid"
    return 10
  fi
  armed=1
  if ! stop_vendor; then
    print -p CANCEL
    wait "$pid"
    return 20
  fi
  print -p VENDOR_STOPPED
  wait "$pid"
  rc=$?
  return "$rc"
}
finish_trial() {
  local rc=$1
  if (( armed )); then
    armed=0
    restore_vendor || { print -u2 '無法確認原廠接手。'; return 21; }
  fi
  return "$rc"
}
if [[ $# == 1 && "$1" == --offline ]]; then
  # Replace every operation that touches the system before exercising the lifecycle.
  function worker {
    [[ "$scenario" != refused ]] || return 10
    print PREFLIGHT_OK
    local reply
    read -r reply || return 11
    [[ "$reply" == VENDOR_STOPPED ]] || return 11
    [[ "$scenario" != failed ]] || return 11
  }
  function stop_vendor { (( ++stops )); [[ "$scenario" != busy ]]; }
  function restore_vendor { (( ++restores )); [[ "$scenario" != lost ]]; }
  for scenario expected in refused 10 busy 20 failed 11 success 0 lost 21; do
    stops=0 restores=0 armed=0
    run_trial
    finish_trial $? 2>/dev/null
    rc=$?
    [[ $rc == $expected && $stops == $restores ]] || exit 30
    (( stops == (expected != 10) )) || exit 31
    print "PASS lifecycle $scenario ($rc)"
  done
  exit 0
fi
[[ $# == 1 && "$1" == --live-reset-once ]] || exit 2
[[ -x "$tool" && -x "$app/Contents/MacOS/U3MacKMLink" && $EUID != 0 ]] || exit 3
zmodload zsh/system || exit 4
zsystem flock -t 0 "$root/KMLink-Reconnect.command" || exit 4
zsystem flock -t 0 "$root/KMLink Reconnect.app/Contents/Resources/KMLink-Reconnect.command" || exit 4
running U3MacKMLink && running GoBridgeDemonU3 || exit 5
running Heartbeat30
[[ $? == 1 ]] || exit 5
trap 'finish_trial $?; exit $?' EXIT
trap 'exit 130' INT TERM HUP
run_trial
exit $?
