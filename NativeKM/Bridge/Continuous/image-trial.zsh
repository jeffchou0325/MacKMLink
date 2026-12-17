#!/bin/zsh -f
set -u -o pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077
base=${0:A:h}
root=${base:h:h:h}
app="$HOME/Library/MacKMLink/U3MacKMLink.app"
[[ $# == 1 ]] || exit 2
case "$1" in
  --simulate-image) live=0 ;;
  --live-fixed-image-once) live=1 ;;
  *) exit 2 ;;
esac
tool="$base/Heartbeat30"
[[ -x "$tool" ]] || exit 3
logfile=/dev/null

vendor_running() {
  pgrep -u "$UID" -x "$1" >/dev/null
}
restore_vendor() {
  if (( ! live )); then
    print 'Simulation only: restore point after NativeKM exit'
    return 0
  fi
  if ! vendor_running U3MacKMLink; then
    open "$app" || return 1
  fi
  for i in {1..25}; do
    if vendor_running U3MacKMLink && vendor_running GoBridgeDemonU3 &&
       ioreg -p IOService -w0 -r -n SmartKMLink -l | grep 'IOUserClientCreator.*GoBridgeDemonU3' >/dev/null; then
      print '原廠 KMLink 已重新接手 SmartKMLink。'
      return 0
    fi
    sleep 1
  done
  return 1
}
if (( live )); then
  [[ -x "$app/Contents/MacOS/U3MacKMLink" ]] || exit 4
  zmodload zsh/system || exit 5
  zsystem flock -t 0 "$root/KMLink-Reconnect.command" || exit 5
  ioreg -p IOUSB -w0 | grep -F 'SmartKMLink@' >/dev/null || exit 6
  vendor_running U3MacKMLink && vendor_running GoBridgeDemonU3 || exit 7
  vendor_running Heartbeat30
  [[ $? == 1 ]] || exit 8
  logfile=$(mktemp "$root/logs/fixed-image-$(date +%Y%m%d-%H%M%S)-XXXXXX") || exit 9
  print -r -- "$logfile"
  date > "$logfile" || exit 9
fi
trap 'restore_vendor || { print -u2 "未確認原廠 KMLink 恢復，請檢查。"; exit 12; }' EXIT
if (( live )); then
  osascript -e 'tell application id "com.oti.U3MacKMLinkWithGOBridge" to quit' || exit 10
  for i in {1..30}; do
    vendor_running 'U3MacKMLink|GoBridgeDemonU3' || break
    sleep 1
  done
  vendor_running 'U3MacKMLink|GoBridgeDemonU3'
  [[ $? == 1 ]] || exit 11
fi
"$tool" "$1" 2>&1 | tee -a "$logfile" | while IFS= read -r line; do
  case "$line" in
    'IMAGE_PASTE_READY seconds=120')
      if (( live )); then
        print '現在請用 Windows 本機鍵鼠在小畫家貼上。NativeKM 將保持連線 120 秒。'
        osascript -e 'display notification "現在請用 Windows 本機鍵鼠在小畫家貼上（Ctrl+V），測試時間 120 秒。" with title "NativeKM 圖片傳輸"' </dev/null >/dev/null 2>&1 &
      else
        print 'Simulation only: paste cue (120 s)'
      fi ;;
    Image*|Download*|Validated*|Stopped*|Final*|postLogin*|warning*|control*|Synthetic*) print -r -- "$line" ;;
  esac
done
rc=$?
print "trial status $rc" | tee -a "$logfile"
exit "$rc"
