# Windows 11 端 KMLink 診斷

將 ZIP 解壓到 Windows 可寫入的本機資料夾。保留 KMLink 運作，雙擊 Start-Diagnostics.cmd。看到 Recording 後開始 180 秒觀測，結束時顯示 Finished。若 Windows 原則禁止執行腳本，請保留錯誤訊息，無須放寬執行原則。程式不要求系統管理員權限。

請在觀測開始後告知 Mac 端，並另行確認是否測試登入。可記下 GO! Bridge 關閉、重新開啟或共享失效的當地時間。結束後同資料夾會有 KMLink-*.jsonl，可先自行查看再附回對話。這個檔案只在本機建立，不自動上傳。

## 紀錄範圍

- UTC 時間與開始時的時區偏移。每次採樣完成後等一秒，狀態改變時記錄。只看名稱符合 KMLink 或 GoBridge 的程序、PID、啟動時間、主視窗控制代碼是否非零。主視窗狀態不能證明視窗可見或已登入。
- 目前列舉到的 USB 裝置中，取 VID_0EA0 或符合名稱的候選裝置。Windows 端 VID/PID 未經實測，空清單不能單獨證明拔線。取樣間短暫的移除也可能未觀察到。
- 讀取目前電源計畫的 USB 選擇性暫停 AC/DC 索引。看不到此設定會標記 notReported 或 unavailable。
- 預設回查六小時睡眠、喚醒、匹配的 Kernel-PnP 及應用程式事件。每次查詢最多 1000 筆，只輸出時間、來源與事件 ID，coverage 表示各來源可見範圍。歷史事件可能不按時間排列，請依 utc 排序。
- 只計算符合名稱的程序目錄，以及 LocalAppData、AppData、ProgramData 下 KMLink、U3KMLink、GoBridge、OTi、SmartKMLink 目錄與其 Logs 子目錄內的 .log 數量及最近修改時間。沒有讀取日誌內容。未輸出裝置序號、視窗標題、原始事件訊息或路徑，不讀取鍵鼠輸入及剪貼簿。

## 選用模式

在該資料夾的 PowerShell 視窗執行 `./KMLink-Diagnostics.ps1 -Seconds 0` 可只做一次快照及歷史查詢。`./Test-Offline.ps1` 僅使用合成資料測試。尚未在實際 Windows 11 驗證。Mac 端的 USB 登入工具不包含在此套件內。
