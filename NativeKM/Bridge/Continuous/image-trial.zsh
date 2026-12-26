#!/bin/zsh -f
set -u -o pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077
base=${0:A:h}
root=${base:h:h:h}
app="$HOME/Library/MacKMLink/U3MacKMLink.app"
[[ $# == 1 ]] || exit 2
case "$1" in
  --simulate-file-heartbeat|--simulate-reverse-file|--simulate-finder-file|--simulate-selected-file|--simulate-sample-file|--simulate-clipboard-files|--simulate-clipboard-sync|--simulate-image|--simulate-mac-screenshot|--simulate-reverse-image) live=0 ;;
  --live-file-notice-only|--live-reverse-file-once|--live-finder-url-check|--live-finder-file-once|--live-finder-file-heartbeat-once|--live-selected-file-once|--live-sample-file-once|--live-clipboard-files|--live-clipboard-sync-180s|--live-fixed-image-once|--live-mac-screenshot-once|--live-reverse-image-once) live=1 ;;
  *) exit 2 ;;
esac
tool="$base/Heartbeat30"
[[ -x "$tool" ]] || exit 3
logfile=/dev/null

vendor_running() {
  pgrep -u "$UID" -x "$1" >/dev/null
}
source "$base/vendor-recovery.zsh" || exit 2

restore_vendor() {
  if (( ! live )); then
    print 'Simulation only: restore point after NativeKM exit'
    return 0
  fi
  local since
  since=$(date '+%Y-%m-%d %H:%M:%S')
  if ! vendor_running U3MacKMLink; then
    open "$app" || { vendor_note '原廠程式無法啟動。'; return 12; }
  fi
  verify_vendor_recovery "$since"
}
if (( live )); then
  [[ -x "$app/Contents/MacOS/U3MacKMLink" ]] || exit 4
  zmodload zsh/system || exit 5
  zsystem flock -t 0 "$root/KMLink-Reconnect.command" || exit 5
  ioreg -p IOUSB -w0 | grep -F 'SmartKMLink@' >/dev/null || exit 6
  vendor_running U3MacKMLink && vendor_running GoBridgeDemonU3 || exit 7
  vendor_running Heartbeat30
  [[ $? == 1 ]] || exit 8
  prefix=fixed-image
  if [[ "$1" == --live-file-notice-only ]]; then prefix=file-notice; fi
  if [[ "$1" == --live-reverse-file-once ]]; then prefix=reverse-file; fi
  if [[ "$1" == --live-finder-url-check ]]; then prefix=finder-url; fi
  if [[ "$1" == --live-finder-file-once ]]; then prefix=finder-file; fi
  if [[ "$1" == --live-finder-file-heartbeat-once ]]; then prefix=finder-file-heartbeat; fi
  if [[ "$1" == --live-selected-file-once ]]; then prefix=selected-file; fi
  if [[ "$1" == --live-sample-file-once ]]; then prefix=sample-file; fi
  if [[ "$1" == --live-clipboard-files ]]; then prefix=clipboard-files; fi
  if [[ "$1" == --live-clipboard-sync-180s ]]; then prefix=clipboard-sync; fi
  if [[ "$1" == --live-mac-screenshot-once ]]; then prefix=mac-screenshot; fi
  if [[ "$1" == --live-reverse-image-once ]]; then prefix=reverse-image; fi
  logfile=$(mktemp "$root/logs/$prefix-$(date +%Y%m%d-%H%M%S)-XXXXXX") || exit 9
  print -r -- "$logfile"
  date > "$logfile" || exit 9
fi
trap 'restore_vendor || exit $?' EXIT
if (( live )); then
  osascript -e 'tell application id "com.oti.U3MacKMLinkWithGOBridge" to quit' || exit 10
  for i in {1..30}; do
    vendor_running 'U3MacKMLink|GoBridgeDemonU3' || break
    sleep 1
  done
  vendor_running 'U3MacKMLink|GoBridgeDemonU3'
  [[ $? == 1 ]] || exit 11
fi
run_trial() {
  if [[ "$1" == --live-clipboard-files || "$1" == --live-selected-file-once || "$1" == --live-finder-file-once || "$1" == --live-finder-file-heartbeat-once || "$1" == --live-finder-url-check || "$1" == --live-reverse-file-once || "$1" == --live-file-notice-only ]]; then
    # AppKit diagnostics can contain a local path. Persist only the tool's stdout.
    "$tool" "$1" 2>/dev/null
  else
    "$tool" "$1" 2>&1
  fi
}
run_trial "$1" | tee -a "$logfile" | while IFS= read -r line; do
  case "$line" in
    'WINDOWS_NOTICE_READY seconds=120')
      if [[ "$1" == --live-file-notice-only ]]; then print -r -- "$line"; fi ;;
    'WINDOWS_FILE_READY seconds=120'|'WINDOWS_FILE_CONFIRM seconds=60'|'WINDOWS_FILE_WRITTEN')
      if [[ "$1" == --live-clipboard-files || "$1" == --live-reverse-file-once ]]; then print -r -- "$line"; fi ;;
    'FINDER_URL_READY seconds=120')
      if [[ "$1" == --live-finder-url-check ]]; then
        print -r -- "$line"
        osascript -e 'display notification "請在 Finder 選一個測試檔按 ⌘C。只檢查網址，不傳檔。" with title "NativeKM 網址診斷"' </dev/null >/dev/null 2>&1 &
      fi ;;
    'FINDER_URL_ACCEPTED') print -r -- "$line" ;;
    'FINDER_COPY_READY seconds=120')
      if [[ "$1" == --live-finder-file-once || "$1" == --live-finder-file-heartbeat-once ]]; then
        print -r -- "$line"
        osascript -e 'display notification "請在 Finder 選取單一測試檔按 ⌘C，核對後再確認傳送。" with title "NativeKM 單檔複製"' </dev/null >/dev/null 2>&1 &
      fi ;;
    'FILE_PICK_READY seconds=120'|'FILE_PASTE_READY seconds=120')
      if [[ "$1" == --live-clipboard-files || "$1" == --live-selected-file-once || "$1" == --live-finder-file-once || "$1" == --live-finder-file-heartbeat-once ]]; then
        print -r -- "$line"
        if [[ "$line" == FILE_PASTE_READY* ]]; then
          osascript -e 'display notification "請在 Windows 本機空白資料夾按一次 Ctrl+V，請勿覆寫。" with title "NativeKM 單檔測試"' </dev/null >/dev/null 2>&1 &
        fi
      fi ;;
    'SAMPLE_PASTE_READY seconds=120')
      if (( live )); then
        print 'SAMPLE_PASTE_READY seconds=120'
        osascript -e 'display notification "請在 Windows 空白測試資料夾按一次 Ctrl+V，請勿覆寫。" with title "NativeKM Sample.txt"' </dev/null >/dev/null 2>&1 &
      fi ;;
    'MAC_SCREENSHOT_READY seconds=120')
      print '請在 Mac 按 Control+Shift+Command+4 框選測試色塊，並確認預覽。'
      osascript -e 'display notification "請在 120 秒內按 Control+Shift+Command+4 框選測試色塊，再確認預覽。" with title "NativeKM 單次截圖"' </dev/null >/dev/null 2>&1 & ;;
    'REVERSE_IMAGE_READY seconds=120')
      if (( live )); then
        print '現在請在 Windows 用 Win+Shift+S 擷取允許分享的測試色塊。'
        osascript -e 'display notification "請在 Windows 用 Win+Shift+S 擷取測試色塊，限 120 秒。" with title "NativeKM 反向圖片測試"' </dev/null >/dev/null 2>&1 &
      else
        print 'Simulation only: reverse image armed'
      fi ;;
    'REVERSE_IMAGE_WRITTEN') print '已將測試圖寫入 Mac，請在預覽程式按 Command+N。' ;;
    'IMAGE_PASTE_READY seconds=120')
      if (( live )); then
        print '現在請用 Windows 本機鍵鼠在小畫家貼上。NativeKM 將保持連線 120 秒。'
        osascript -e 'display notification "現在請用 Windows 本機鍵鼠在小畫家貼上（Ctrl+V），測試時間 120 秒。" with title "NativeKM 圖片傳輸"' </dev/null >/dev/null 2>&1 &
      else
        print 'Simulation only: paste cue (120 s)'
      fi ;;
    "PASS reverse file "*|"Offline reverse file:"*|"PASS Finder "*|"Offline Finder file:"*|"PASS selected "*|"Offline selected file:"*|Selected*|"PASS sample "*|"Offline sample file:"*|Sample*|"PASS clipboard "*|"Offline mixed clipboard:"*|Sync*|Clipboard*|Reverse*|Image*|Download*|Validated*|Stopped*|Final*|postLogin*|warning*|recovered*|Heartbeat*|control*|Synthetic*) print -r -- "$line" ;;
  esac
done
rc=$?
print "trial status $rc" | tee -a "$logfile"
exit "$rc"
