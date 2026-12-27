#!/bin/zsh -f
# Standalone foreground trial. Never invoked by image-trial, login items, or polling jobs.
set -u -o pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077
[[ $# == 1 && ( "$1" == --observe-only || "$1" == --observe-switch-60s || "$1" == --recover-once ) ]] || exit 2
(( EUID != 0 )) || exit 3
base=${0:A:h}
root=${base:h:h:h}
app="$HOME/Library/MacKMLink/U3MacKMLink.app"
daemon_exe="$app/Contents/PlugIns/GoBridgeDemonU3.app/Contents/MacOS/GoBridgeDemonU3"
[[ -x "$app/Contents/MacOS/U3MacKMLink" && -x "$daemon_exe" ]] || exit 3
source "$base/vendor-recovery.zsh" || exit 3
source "$base/recovery-controller.zsh" || exit 3
recovery_armed=0
recovery_epoch=""
recovery_lock() {
  zmodload zsh/system || return 1
  zsystem flock -t 0 "$root/KMLink-Reconnect.command" || return 1
  zsystem flock -t 0 "$root/KMLink Reconnect.app/Contents/Resources/KMLink-Reconnect.command"
}
vendor_running() { pgrep -u "$UID" -x "$1" >/dev/null; }
recovery_since() { date -v-10M '+%Y-%m-%d %H:%M:%S'; }
recovery_now() { date '+%Y-%m-%d %H:%M:%S'; }
recovery_main() {
  local pid
  pid=$(pgrep -u "$UID" -x U3MacKMLink) || return 1
  [[ "$pid" == <-> ]] || return 1
  print -r -- "$pid"
}
recovery_device() {
  ioreg -p IOUSB -w0 | LC_ALL=C awk '
    /SmartKMLink@/ {
      seen++
      if (match($0,/SmartKMLink@[0-9a-fA-F]+  *<class IOUSBHostDevice, id 0x[0-9a-fA-F]+,/))
        identity=substr($0,RSTART,RLENGTH)
    }
    END { if (seen!=1 || !identity) exit 1; print identity }'
}
recovery_guard() {
  vendor_running Heartbeat30
  [[ $? == 1 ]] || return 1
  [[ "$(recovery_device)" == "$1" && "$(recovery_main)" == "$2" && "$(vendor_owner)" == "$3" &&
     "$(ps -ww -p "$2" -o comm=)" == "$app/Contents/MacOS/U3MacKMLink" &&
     "$(ps -ww -p "$3" -o comm=)" == "$daemon_exe" ]]
}
recovery_consent() {
  # Both hosts must be idle. The bridge exposes no reliable cross-host busy flag.
  osascript >/dev/null 2>&1 <<'OSA'
set choice to display dialog "原廠程式仍在等候第一筆心跳。請確認兩端清醒、有本機鍵鼠、沒有傳檔或其他共享操作，並保持閒置直到檢查結束。只會正常重開 Mac 原廠一次，不重置 USB。" buttons {"取消", "確認閒置並重開一次"} default button 1 cancel button 1 giving up after 30 with title "NativeKM 恢復測試"
if gave up of choice or button returned of choice is not "確認閒置並重開一次" then error number -128
OSA
}
recovery_quit() {
  # Address the existing PID, never launch an application just to ask it to quit.
  osascript -l JavaScript - "$1" "$app" >/dev/null 2>&1 <<'JXA'
ObjC.import('AppKit')
function run(argv) {
    const app = $.NSRunningApplication.runningApplicationWithProcessIdentifier(Number(argv[0]))
    if (!app || app.isNil() || ObjC.unwrap(app.bundleIdentifier) !== 'com.oti.U3MacKMLinkWithGOBridge' ||
        ObjC.unwrap(app.bundleURL.path) !== argv[1] || !app.terminate) throw Error('quit refused')
}
JXA
}
recovery_stopped() {
  vendor_running 'U3MacKMLink|GoBridgeDemonU3|Heartbeat30'
  [[ $? == 1 ]]
}
recovery_open() { open "$app"; }
recovery_exit() {
  local rc=$1
  trap - EXIT
  trap '' INT TERM HUP
  if (( recovery_armed )); then
    recovery_start_once || rc=11
  fi
  print "Recovery status=$rc"
  exit "$rc"
}
trap 'recovery_exit $?' EXIT
trap 'exit 130' INT TERM HUP
recovery_run "$1"
exit $?
