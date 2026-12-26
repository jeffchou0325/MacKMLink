# BenQ RD320U DDC/CI 唯讀診斷

這是 Apple Silicon Mac 的獨立命令列工具，與 NativeKM、Hagibis 和 Display Pilot 2 分開運作。只判斷讀取結果、查詢順序的關聯與能力宣告，不驗證 USB 實際切換或畫面是否維持原輸入。

## 建置與離線測試

在本目錄執行 `./build.sh`。輸出放在 .build，測試程式只連結 Probe.c 和合成對端。建置腳本另檢查實機程式會在列舉前拒絕空參數、重複參數和設定指令。可另跑記憶體與未定義行為檢查。

```sh
clang -std=c11 -Wall -Wextra -Werror -O1 -g -fsanitize=address,undefined -fno-sanitize-recover=all Probe.c tests.c -o .build/TestsSan
.build/TestsSan
```

## 單次實機查詢

須先得到當次同意，保持螢幕、訊號來源與 USB 接線不變。不要同時操作 Display Pilot 2 或其他 DDC 工具。以一般使用者在本目錄只執行當次同意的模式。不使用 sudo，不接受自訂控制碼、目標或數值。若查詢失敗請保留原設定，不自動重試或啟用 DDC/CI。

main.c 只選唯一的 External DCPAVServiceProxy。先核對 EDID 標頭、BNQ、型號 RD320U、區塊數與校驗，固定同一個服務並在每次傳輸前後核對，最後再次比對 EDID。遇到多個外接服務、名稱不同或未提供完整 EDID 時可能保守拒絕。只輸出查詢結果，不輸出 EDID、序號及原始能力字串。使用非公開 IOAVService API，macOS 相容性須由實機確認。

2026-12-24 依本機 Display Pilot 2 1.12.19 的 libMonitor 與 RD 模組 arm64 讀取流程核對。DDC/CI 需要先透過 IOAVServiceWriteI2C 送出查詢封包，再讀取回覆。兩層限制只允許 Get VCP 0x01（0x10 亮度、0x60 影像來源、0xE4 候選 KVM、0x6B 與 0x6F 待辨識）及 Capabilities 0xF3 分頁，不提供 Set VCP。每次執行共用 15 秒總期限。

### 原始查詢

`./.build/RD320URead --read-once` 保留原查詢順序，讀 0x60、0xE4 和能力清單，不讀亮度。能力清單最多 2,048 bytes、65 頁。讀取 0x60 作為基準，無有效回應時停止；若 0xE4 回覆為空或格式不符，仍可比對能力宣告。傳輸錯誤或身分變動即停止。

### 原始查詢解讀

- 0xE4 回覆 ok 僅確認本次可讀。Display Pilot 2 通用定義中 02、03、04 分別對應 USB-B、USB-C、Auto。RD320U 專屬設定未列出 Kvm，這些名稱只作候選解釋。最大值不代表可選清單。
- capabilities 中 vcp=1 表示有功能清單，E4=1 表示直接列出該控制碼。value02、value03、value04 只計入 E4 自己的參數。缺項、nullReply、invalidReply 或 transportError 均不足以判定韌體不支援。unsupported 表示該次讀取被裝置明確拒絕。
- 退出碼 0 表示兩個控制碼可讀且有可解析的 vcp 清單，2 是參數或權限不符，3 是服務或身分未確認，4 是目標變動或無法再次確認，5 是部分或未完成的查詢。任何結果都不等於可寫入或可獨立切換。驗證切換需另行評估及授權。

## 唯讀交叉驗證（2026-12-24）

`./.build/RD320URead --cross-check` 須另得當次同意。只按固定順序發出五次 Get VCP，不先查其他 VCP、不查能力清單、不設定亮度、不切換影像或 USB。開始前及結束後核對 EDID。每筆需通過校驗、回覆類別、狀態及回傳控制碼檢查，任一筆失敗即停止，後續標為 notQueried，整組不判讀。偵測目標變更時丟棄結果。

| 次序 | 查詢 | 用途 |
|---|---|---|
| 1 | 0xE4 | 初始觀察，無法得知其他工具先前做過哪些查詢 |
| 2 | 0x10 | 亮度參考值 |
| 3 | 0xE4 | 對照第 2 筆 |
| 4 | 0x60 | 影像來源參考值 |
| 5 | 0xE4 | 對照第 4 筆 |

目前值 current 和最大值 max 各自使用完整 16 位元判讀。兩個參考值相同時優先回報 equalReferences，表示此欄無法區分。若參考值不同，第 3、5 筆各自吻合前一筆則為 matchesBothPredecessors，與前值殘留的假設相符。三筆 0xE4 相同則為 stable，僅代表本次未觀察到變化。其他變化為 otherVariation。若有無效或缺失回覆則為 incomplete。

此模式退出碼 0 代表五筆讀取皆有效，包含參考值相同而無法區分的情形。2、3、4、5 沿用上節的錯誤分類。單輪結果不能證明因果，也無法證實 0xE4 對 RD320U 的功能或可寫性。上次原始查詢兩碼均回傳 0x0013，這個讀值不作為新一輪參考值。

離線測試以合成對端核對五個封包的順序和內容，包含欄位分歧、參考值相同、錯誤回傳控制碼、30 組失敗注入和 15 個身分變動時點。所有模式都拒絕額外參數和設定操作。

## invalidReply 細部診斷（2026-12-24）

首次實機交叉查詢停在第一筆 0xE4，只有 invalidReply，未保留原始回覆，不能回推原因。第二次首筆為 reason=featureType，當時未輸出實際類型值。交叉查詢仍在第一個錯誤停止，後續為 notQueried。能力清單解析和原始查詢模式的停止規則不變。

| reason | 判讀 |
|---|---|
| emptyBuffer、allZero、allFF | 介面提供零長度、全 00 或全 FF 的緩衝區。合法的 DDC 空回覆仍為 nullReply |
| bufferLength、lengthFlag、bodyLength | 緩衝區長度不合、長度旗標不合、宣告長度超出緩衝區或非預期的有效資料長度 |
| checksum | 校驗失敗，後續欄位不可信 |
| controlMismatch | 校驗通過但控制碼不符。echoed 顯示實際回傳的控制碼 |
| sourceAddress、replyOpcode、resultCode | 來源、回覆命令或結果碼不合規格 |
| featureType | 回覆第 6 個位元組超出工具接受的 0x00、0x01，另列 featureType=0xNN，仍拒收 |
| invalidExchange | 查詢轉接層拒絕請求 |

先檢查緩衝區界線和填充值，再檢查來源、長度、校驗及回覆欄位。bufferBytes 是介面提供的緩衝區大小，實機 IOAV 固定要求 11 bytes，無法得知線上實際收到多少位元組。declaredBody 是回覆自行宣告的長度。全零或全 FF 本身不能證明螢幕不支援該命令。原始查詢和交叉驗證對無效回覆不輸出目前值、最大值或原始封包。

離線已用相同的四組合成輸入比對新舊輸出。測例另涵蓋合法空回覆、部分為零、校驗與控制碼同時錯誤、宣告長度邊界、每個查詢位置的停止及目標變動。下一次實機仍需先取得當次同意。

### 功能類型與 KVM 值的區別

各 Get VCP 模式共用解析流程。只有前置檢查通過、控制碼相符且結果碼為零，才檢查功能類型。合成範例 `invalidReply reason=featureType featureType=0x0A` 中的 0x0A 只示範格式。測試覆蓋 256 種類型值，包含先前檢查失敗時不保留類型的案例。

離線核對本機 Display Pilot 2 的 arm64 程式。libRDPackage-1.12.19.0 的 DpKvmSwitch::getKvmSwitch（0xcda04）以 0xE4 呼叫 getVCP。libMonitor 的 MacDDC::read 將第 6 個位元組納入 XOR 校驗（0x25718），校驗通過後複製回覆（0x25aa4）。MonitorModel::getVCP 讀取目前值與最大值（0x31cdc、0x31ce8）。在這條讀取路徑未見依功能類型選擇 KVM 的分支。通用 KVM 候選值 02、03、04 屬於目前值欄，不能拿來解讀功能類型。這些程式行為無法證明 RD320U 韌體定義了自訂類型。

## 單筆 0xE4 欄位觀察（2026-12-24）

第三次交叉實測的第一筆為 featureType=0x2C（44），當時未輸出後兩欄。離線重查上述兩個模組的 arm64 讀取路徑，沒有找到將第 6 個位元組與 0x2C 比較的分支。第 6 個位元組參與校驗，第 7–8、9–10 個位元組才分別是最大值與目前值的位置。校驗通過不代表欄位有已知語意。單次樣本不足以區分廠商擴充、固定填充值或殘留資料，不能把 44 當成 USB 選項。

另得當次同意才能執行 `./.build/RD320URead --observe-e4`。僅發一次 Get VCP 0xE4，不查其他控制碼或能力清單，不重試。沿用唯一目標、前後 EDID、傳輸身分檢查、封包白名單與 15 秒期限。身分變動丟棄結果，退出 4。沒有設定或切換指令。

- 合法類型列出 featureType、current 和 max，退出 0。
- 僅當前置檢查全通過且唯一拒收原因為 featureType，額外列出標記為 REJECTED 的 observedMax 和 observedCurrent（16 位元十六進位）。仍為 invalidReply，退出 5，正式欄位保持零，不做 KVM 映射或交叉判讀。
- 其他拒收不顯示額外欄位。所有模式均不輸出原始封包。即使觀察值恰好為 2、3、4 或與先前影像來源一致，也無法單憑它確定上游或前值殘留。

## V025 的 0x6B 和 0x6F 唯讀診斷（2026-12-24）

V025 先前 0xE4 實測的初始 current/max 為 0000/3201，讀亮度後為 0064/0064，讀輸入後為 0013/0013，兩次均與前一筆一致。這只支持前值殘留的假設。新模式不需要先讀 0xE4，避免額外查詢改變觀察條件。

本機 Display Pilot 2 的 libMonitor（arm64）在 MonitorLogger::vcpCodeString 的不同對照表，將 0x6B 分別標示為資料專用 USB 上游的輸入、色彩強度、白色背光，0x6F 則有 Smart KVM 和綠色背光兩種名稱。libRDPackage-1.12.19.0 的 DpSmartKvm::getState（0xcf4e4）讀 0x6F 後與 1 比較，描述開關狀態。DpKvmSwitch::getKvmSwitch 使用另一個控制碼 0xE4。RD320U_ext.xml 未列出 Kvm 或 SmartKvm Type。沒有足夠依據將任一數值對應為 USB-B、USB-C 或 Auto。

每個模式需當次授權，不能合併參數。沿用前後 EDID、固定服務身分、封包雙重檢查、首錯停止、不自動重試及總期限。

| 參數 | 唯讀範圍 |
|---|---|
| `--usb-capabilities` | 僅讀能力分頁，沿用 2048 bytes、65 頁上限。只在成功解析 vcp 清單後列出 listed6B、listed6F，排除其他控制碼的參數及巢狀廠商欄位。未提供清單時不判定缺項。 |
| `--cross-6b` | 6B → 10 → 6B → 60 → 6B |
| `--cross-6f` | 6F → 10 → 6F → 60 → 6F |

交叉模式沿用上述 16 位元 current、max 分別比較及退出碼。三筆相同只代表本輪穩定，兩次跟隨前值也不能證明因果。能力宣告與可讀性均不證明可寫、可獨立切換或畫面能保持不變。不提供 Set VCP。離線測試包含兩種候選各自的穩定、前值殘留、參考值相同、混合欄位、30 組失敗注入、15 個身分變動時點，以及能力清單的直接項目與巢狀值。合成測試不代表 V025 對兩碼的實際反應。
