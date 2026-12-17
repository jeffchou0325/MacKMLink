#!/bin/zsh -f
set -u
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077
base=${0:A:h}
app="$HOME/Library/MacKMLink/U3MacKMLink.app"
logs="$HOME/Library/Logs/KMLink Reconnect"
mkdir -p "$logs" || exit 1
zmodload zsh/system || exit 1
if ! zsystem flock -t 0 "$0" 2>/dev/null; then
  print '無法鎖定工具，可能已有重連正在執行。'
  exit 1
fi
report=$(mktemp "$logs/$(date +%Y%m%d-%H%M%S)-XXXXXX") || exit 1
print "診斷紀錄 $report"
say_status() { print -r -- "$*" | tee -a "$report" }
stop_now() { say_status "$1"; exit 1 }
running() {
  pgrep -u "$UID" -x "$1" >/dev/null
  case $? in
    0) return 0 ;;
    1) return 1 ;;
    *) stop_now '無法查詢程序，停止重連。' ;;
  esac
}
usb_present() { ioreg -p IOUSB -w0 | grep -F 'SmartKMLink@' >/dev/null }
snapshot() {
  "$base/KMLink-check.command" "$1" >>"$report" 2>&1 ||
    say_status '部分診斷資料無法讀取，請參考紀錄。'
}
[[ -x "$app/Contents/MacOS/U3MacKMLink" ]] || stop_now "找不到程式 $app"
say_status '正在保存重連前的狀態。如有檔案傳輸，請按 Ctrl+C 取消。'
snapshot 30m
usb_present || stop_now 'Mac 未偵測到 SmartKMLink，保留原程序，請檢查螢幕 Hub 連線。'
if running U3MacKMLink; then
  say_status '正在正常結束 KMLink，如程式詢問是否結束，請確認。'
  osascript -e 'tell application id "com.oti.U3MacKMLinkWithGOBridge" to quit' >>"$report" 2>&1 ||
    stop_now '結束要求未完成，請查看紀錄或確認 Terminal 的自動化權限。'
fi
for i in {1..30}; do
  if ! running U3MacKMLink && ! running GoBridgeDemonU3; then
    break
  fi
  sleep 1
done
if running U3MacKMLink || running GoBridgeDemonU3; then
  snapshot 2m
  stop_now '主程式或背景程序仍在執行，未強制結束或重複啟動。'
fi
say_status '正在啟動 KMLink，等待背景程序。'
open "$app" >>"$report" 2>&1 || stop_now '程式無法啟動，請查看紀錄。'
for i in {1..25}; do
  if running U3MacKMLink && running GoBridgeDemonU3; then
    break
  fi
  sleep 1
done
sleep 2
snapshot 2m
usb_present || stop_now '重啟後未偵測到 SmartKMLink，請保留紀錄。'
running U3MacKMLink || stop_now '未偵測到主程式，請保留紀錄。'
running GoBridgeDemonU3 || stop_now '未偵測到背景程序，請保留紀錄。'
say_status 'Mac 已偵測到裝置及兩個程序。請切換到 Windows，實測滑鼠和鍵盤。'
