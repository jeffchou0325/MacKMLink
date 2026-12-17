#!/bin/zsh
set -eo pipefail
date
echo '目前 USB 裝置與程序'
ioreg -p IOUSB -w0 | awk '/SmartKMLink@|USB Receiver@| Hub@/{print}'
for app in U3MacKMLink GoBridgeDemonU3; do
  if pid=$(pgrep -x "$app"); then
    ps -p "${pid//$'\n'/,}" -o pid,lstart,state,comm
  else
    echo "$app 查無程序或無權讀取"
  fi
done
echo '近期連線紀錄（預設 3 小時，僅顯示系統保留的事件）'
/usr/bin/log show --last "${1:-3h}" --style compact --predicate '
(process == "icdd" AND (eventMessage CONTAINS "SmartKMLink" OR eventMessage CONTAINS "USB Receiver"))
OR (process == "GoBridgeDemonU3" AND
(eventMessage BEGINSWITH "Remote is " OR eventMessage BEGINSWITH "USB Device removed"
OR eventMessage BEGINSWITH "===Device opened" OR eventMessage BEGINSWITH "Device closed"
OR eventMessage BEGINSWITH "checkRemoteDev error" OR eventMessage BEGINSWITH "error from asynchronous"
OR eventMessage BEGINSWITH "wait to recv alive msg" OR eventMessage BEGINSWITH "close device"))' |
awk '/icdd\[/ && /0, 0, 0/ && /SmartKMLink|USB Receiver/ {print $1,$2, /SmartKMLink/ ? "SmartKMLink" : "USB Receiver", /Removed/ ? "removed" : "detected"; n++}
 /GoBridgeDemonU3\[/ && /OTiTransfer/ && !/close device [0-9]/ {print; n++}
 END {if(!n) print "查詢範圍內未取得符合的事件"}'
