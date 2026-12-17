# NativeKM USB 資料通道研究

2026-12-17，Mac 端 U3MacKMLink 1.0.0.17。以下為本機 x86_64 二進位檔的靜態分析，未觀測 Windows 封包。地址為 otool -tvV 中相對於 image base 的偏移。用 otool -ov 查 GoBridgeDemonU3 的 Objective-C 方法位置。

| 檔案 | SHA-256 |
|---|---|
| GoBridgeDemonU3 | 6f0c10fa76112718c31747b47696b2f3b61fc1444e2e47f62248acb0e5e925f7 |
| OTiTransfer | d5494345c28af218b8bce51a4dfd84e9eaa3fd305ce1eba82a525ccf61c3fd8f |

## USB 收發

OTiTransfer 的 openDev 在 0x415a 指定 class 0xff，0x418d 取用物件內偏移 0x18 的介面欄位。2026-12-17 唯讀查詢設定索引 0 的介面 5、alt 0，端點描述順序為 0x08、0x89、0x0A、0x8B。以下數字是 IOKit pipeRef，不能直接當 USB endpoint address 使用。

| pipeRef | Mac 方向 | 每次緩衝區大小 | 靜態證據 |
|---|---|---:|---|
| 1 | 送資料 | 262144 | 0x5e81–0x5e98 |
| 2 | 收資料 | 262144 | 0x4f4f–0x4f66 |
| 3 | 送心跳 | 63 | 0x5b89–0x5ba1 |
| 4 | 收心跳 | 63 | 0x6505–0x6519、0x4ff7–0x500e |

sendAliveMsgThread 的 0x59d4–0x59e7 將緩衝區清零，首位元組設為 1。readAliveMsgDone 的成功分支在初次切換旗標時發出通知 2，再排入資料讀取，後續可重新排入心跳讀取。這不足以確認 Windows 心跳內容、時限、哪方先發或是否需其他初始化。不可把 USB 寫入成功視為對端已登入。

## 單一資料框及登入

GoBridgeDemonU3 0x4b25–0x4e0d 將命令分片。每片五個小端 UInt32 依序為推定的分片流水號、訊息序號、從零起算的分片索引、總片數和本片有效長度。每片最多 0x3ffd8 位元組。0x262b8 起先清零再填入資料。OTiTransfer 0x79ee–0x7a23 將 0x3ffec 位元組的內容加上開頭 20 位元組的副本，收端 0x52d7–0x5310 比較首尾。首尾相同無法保證內文完整。原廠另有全零標頭的特殊路徑，尚未建模。

LoginCommand 的父類別鏈為 OTiCommand、Command。0x45dd、0x5734–0x5743 及 0x55e2–0x56cf 組出命令 1、OS 代碼一位元組、code page 兩位元組大端、UTF-8 位元組數一位元組、名稱。0x161a8–0x16232 的呼叫將 code page 設為零。0x581e 的接收分支會看 remoteIsBigEndian，故解析器需明示順序。初期離線測試使用合成 OS 值與名稱。Continuous 目錄另有單向及雙向登入測試，只有雙向模式會回覆一次驗證通過的對端登入要求。TextClipboard 目錄提供固定字串測試及同步核心。Continuous 已接入限時系統剪貼簿同步模式，尚未實機驗證。未實作傳輸重同步、授權檢查或檔案操作。

## 離線重現

從本目錄執行。兩項測試都只用合成資料。DescriptorCheck 只有明示 --inspect-descriptor 才會查詢實機。該選項僅讀設定索引 0，描述順序仍須與 IOKit 實際 pipe 對照。

```sh
build=$(mktemp -d)
swiftc BridgeWire.swift main.swift -o "$build/check" && "$build/check"
swiftc -import-objc-header ../USB.h DescriptorCheck.swift -o "$build/descriptor" && "$build/descriptor" --offline
```

## 單次雙向心跳測試

在本目錄執行 `./Heartbeat/build.sh` 可編譯並執行 18 個模擬情境。`Heartbeat/HeartbeatTrial` 無參數或使用 `--offline` 都只使用模擬傳輸。模擬對端採用與 Mac 相同的 63 位元組內容，此假設尚待確認。

只有明示 `--live-heartbeat-once` 才會走實機路徑。實機測試前需另行確認。工具不會代為關閉或重開原廠程式。它檢查原廠程序及裝置識別，非強制開啟介面 5，核對 pipeRef 1–4 的端點順序後，先向 4 排入一次讀取，再向 3 排入一次寫入。等待完成的期限為五秒，逾時要求取消未完成的操作，退出時關閉介面。結果列出端點、狀態及長度。內容不符時另列差異數、第一個差異位置及是否全零，不輸出接收原文。

收發都成功且內容符合預期，僅表示觀察到雙向心跳，對端可能主動送出訊息。若收到未知格式，工具回報 unexpectedInput，不能據此判定 Windows 離線。此工具不實作登入、資料傳輸或自動重連。

2026-12-17 14:02:59 台北時間，Mac 原廠程序退出後實測一次。介面 5 的 pipe 1–4 依序對應 0x08、0x89、0x0A、0x8B，均為 bulk，最大封包 512 bytes。pipe 3 寫入及 pipe 4 讀取各回報狀態 0、63 bytes。內容與 Mac 模板不同，工具回報 unexpectedInput。當時未收集差異統計，無法推定差異位置、遠端訊息語義或因果關係。測試後原廠背景程序重新取得裝置。

2026-12-17 14:06:45 台北時間，第二次單次實測。pipe 3 寫入與 pipe 4 讀取均回報 status=0、63 bytes。統計為 count=1、firstOffset=0、allZero=false。對照 Mac 模板可推得接收首位元組介於 0x02 和 0xFF，其餘 62 bytes 全零。未記錄首位元組的實值或封包原文。嚴格比對仍回報 unexpectedInput，不能據此指定 Windows 標記或判定已登入。測試後確認原廠背景程序重新取得 USB 裝置。
