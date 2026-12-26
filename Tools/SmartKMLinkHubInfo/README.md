# SmartKMLink 上游 Hub 描述符查詢

本工具與 Reconnect、SmartKMLinkReset、NativeKM 傳檔程式獨立。查詢上游 USB 2.0 Hub 宣告的邏輯供電模式，不判斷子裝置是否健康，不測試實際電壓。沒有重置、切換電源、拔除驅動、接管鍵鼠或存取剪貼簿的功能。

## 離線驗證

在本目錄執行 `./build.sh`。需要 macOS 與 Xcode Command Line Tools。建置產物位於 `.build/`。測試以模擬的目標與回覆執行 queryHub，不連結實機查詢程式碼。另以錯誤參數檢查命令列會先拒絕，不使用實機入口。

2026-12-22 跑過 359 項離線測例，涵蓋身分、重複或遺失的目標、前後變動、固定要求欄位、失敗不重試、所有 256 個低位元組、長度與類別錯誤、保留位及可變長度點陣欄位。相同測例另以 AddressSanitizer 和 UndefinedBehaviorSanitizer 通過。實機的 IORegistry 屬性與驅動程式是否允許要求仍需另行驗證。

## 實機界線

先取得當次明確同意。保持接線不變，避免同時傳檔或進行其他裝置操作。一般使用者執行一次 `./.build/HubInfo --read-once`。這是主動的唯讀 USB 查詢，與只讀 macOS 快取不同。不可使用 sudo。若遭拒或逾時就停止，沒有改用獨占權限或其他 API 的備援。

固定核對先前觀察到的 AppleUSB20HubPort 第 3 埠（00133000）、直接上游 AppleUSB20Hub 和 IOUSBHostDevice（00130000，0BDA:5411，裝置類別 9）。目標是 Hub，SmartKMLink 本身不必仍在裝置樹。使用保留的 Hub 物件，查詢前後比對三個 registry ID。這無法識別第一次查詢前被換到同位置的同型號硬體。

唯一允許的要求是裝置到主機的 Hub 類別 GET_DESCRIPTOR（0xA0、0x06、0x2900、wIndex=0）。最多一次，兩個逾時欄位各為 2000 ms，這不是整支程式的執行時間保證。以 71 bytes 緩衝區涵蓋兩個可變長度欄位，核對實收長度、描述符型別 0x29、埠數與 wHubCharacteristics。無效或不完整回覆不推論供電能力。輸出不含序號、原始資料或檔案資訊。

| 結果 | 解讀 |
|---|---|
| individual | 宣告可逐埠切換，未實測實體供電隔離 |
| ganged | 宣告整組切換，不能假設第 3 埠可單獨斷電 |
| reservedOrLegacy | USB 2.0 保留值，舊規格可能表示不支援，視為未確認 |
| unknown | 本輪未取得可採信的描述符 |

退出碼 0 代表讀到合格描述符，2 為參數錯誤，3 為拒絕 root，4 為目標不符或查不到，5 為身分變動，6 為無法取得裝置介面或讀取失敗，7 為描述符不合格。任何結果均不會接續電源操作。

參考 [USB 2.0 規格](https://www.usb.org/document-library/usb-20-specification) §§11.11、11.23.2.1、11.24.2.5，及本機 SDK 的 IOUSBLib.h（DeviceRequestTO）。[uhubctl 硬體限制](https://github.com/mvp/uhubctl#what-is-usb-per-port-power-switching)說明宣告獨立控制仍可能共用電源。先前故障背景見[單埠恢復分析](../SmartKMLinkReset/README.md)。
