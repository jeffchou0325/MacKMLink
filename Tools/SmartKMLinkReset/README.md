# SmartKMLink 單次重置實驗

此目錄獨立於兩個既有 Reconnect 入口。從本目錄執行 `./build.sh` 建置並跑離線測試。合成資料測試與模擬程序不接觸 USB、原廠程式或剪貼簿。

取得本輪明確同意、確認沒有跨機傳檔、兩端清醒且有本機鍵鼠後，才可執行 `zsh -f trial.zsh --live-reset-once`。勿直接呼叫內部 helper。不要用 sudo。測試期間勿同時重連、拔插裝置或啟動 NativeKM。

工具鎖定專案內兩個重連腳本，要求 Mac 原廠程序已接手且 Heartbeat30 未執行。只辨識單一 0EA0:7301、bcdDevice 256、介面 5 類別 255 的 USB 裝置。若查到 IOMedia、BSD 名稱或下游 USB 裝置即停止。這是保守檢查，未掛載的媒體也可能使測試停止。其他位置的 App 副本不共用此鎖。

原廠正常退出後，比對相同位置和原始 registry entry，嘗試以預設選項獨占開啟。再次檢查後最多呼叫一次 IOUSBHostDevice reset，不強制搶占、不重置上游 Hub。裝置所有介面會中斷，無法保證 Windows 或硬體斷電重啟。最多輪詢 20 次，要求同一位置有新的 registry entry。相同型號若被手動換到原位置，僅靠這些條件無法辨別。

開始退出原廠程式後，正常退出、失敗或收到 INT、TERM、HUP 時都會嘗試恢復。若程序被強制終止或裝置消失，可能需要手動重開原廠程式或重新插拔。原廠程序接手不代表雙向心跳或鍵鼠切換成功，須實際跨機確認。

| 退出碼 | 意義 |
|---|---|
| 0 | 觀察到重新辨識與原廠接手 |
| 2–5 | 參數、環境、鎖定或程序條件不符 |
| 10 | 裝置或原廠接手預檢未通過 |
| 11 | 重查、獨占開啟或重置失敗 |
| 12–13 | 重置後裝置狀態不符或逾時 |
| 20 | 無法確認原廠已退出，取消重置 |
| 21 | 無法確認原廠恢復，優先回報此狀態 |
| 130 | 收到中斷訊號 |

## 2026-12-22 單埠恢復可行性（僅離線分析）

沿用當天故障時段保存的唯讀觀察，不代表目前拓樸。SmartKMLink 先前在 AppleUSB20HubPort@00133000，上游 00130000 為 0BDA:5411，相鄰 00134000 為另一個 Hub。位置是定位線索，不能用來證明接到同一硬體。

- 本機 SDK IOUSBHostFamilyDefinitions.h 的 port-status 是 Apple 狀態欄位。以編譯期斷言核對，目標 256 的速度欄為 Full，Enabled、Resetting、Suspended、Overcurrent 都未設。相鄰 4864 為 High 且 Enabled。不能把 256 誤讀為 USB Hub 類別的供電位元，亦不能證明仍有可通訊的子裝置。位址與列舉失敗累計各 8，缺少事前基線。
- 目前 reset.m 需要找到介面 5 與父裝置，物件已消失時會拒絕。SDK IOUSBHostDevice.h 的 resetWithError: 會終止目標和子裝置並嘗試重新列舉。不可將上游 Hub 代入，會波及其他裝置。[Apple 裝置重置語意](https://developer.apple.com/documentation/usbdriverkit/iousbhostdevice/reset)
- [USB 2.0 規格](https://www.usb.org/document-library/usb-20-specification) §11.5.1.5 的單埠 Reset 要求埠不在 Powered-off 或 Disconnected。§11.23.2 的 Hub 描述符 wHubCharacteristics 最低兩位用來判別供電切換模式。重置資料連線與切斷供電是兩個不同的測試。SDK IOUSBHostControllerInterface.h 要求專用 entitlement，其 PortReset 訊息並不證明一般 App 可接管現有外接 Hub。
- [uhubctl 硬體說明](https://github.com/mvp/uhubctl#what-is-usb-per-port-power-switching) 指出部分 Hub 切資料但不切電。[同 VID/PID 的其他產品案例](https://github.com/mvp/uhubctl/issues/237) 不足以判定本機板級供電。現有紀錄缺本機 Hub 的電源模式、伴隨埠關係與實際供電隔離證據。
- 下一個可區分的觀察是經另行確認後只讀 macOS IORegistry 的快取資料，核對位置、父子關係、速度與 Enabled、失敗計數差值、伴隨埠與可見能力欄位。若缺描述符，保留未知，不自動改用主動 USB 請求。未驗證隔離前不要嘗試整組斷電、上游重置或移除驅動。
