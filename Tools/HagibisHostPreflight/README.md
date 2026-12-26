# Hagibis 主 Host 雙通道唯讀預檢

獨立工具，依 2026-12-24 Mac 的 IORegistry 快照及使用者接線對應兩層 Hub。只查 RD320U 兩條通道的邏輯供電宣告，不控制連接埠、不測試切換、不重置、不驅動鍵鼠、不讀剪貼簿。沒有串接 NativeKM、Reconnect 或原有重置工具。實體晶片型號、兩個埠是否共用供電及 Windows 端是否供電均無法由描述符證明。

## 離線驗證

在本目錄執行 `./build.sh`。模擬測試只連結 Foundation、Preflight.m 和 Storage.m，實機程式只以無效參數測試提前退出。合成的埠數和供電旗標不是實測值。

```sh
clang -fobjc-arc -Wall -Wextra -Werror -framework Foundation -O1 -g -fsanitize=address,undefined -fno-sanitize-recover=all Preflight.m Storage.m tests.m -o .build/TestsSan
.build/TestsSan
clang --analyze -fobjc-arc -Wall -Wextra -Xanalyzer -analyzer-output=text Preflight.m Storage.m main.m
```

## 固定範圍

| 通道 | RD320U | 其第 3 埠的 Hagibis | 其餘允許的裝置 |
|---|---|---|---|
| USB 2 | 0BDA:5420 @00100000 | 0BDA:5411 @00130000 | 第 4 埠 1A40:0801 @00134000 → 第 3 埠 Logitech 046D:C548 @00134300，須有滑鼠 HID 介面 |
| USB 3 | 0BDA:0420 @00200000 | 0BDA:0411 @00230000 | 第 3 埠 SmartKMLink 0EA0:7301 @00233000，須有供應商介面 5 |

同一 XHCI 下兩個根埠需符合基準。逐層比對父子關係、裝置位置、速度代碼、bcdDevice、Hub 驅動與埠號。兩條分支共七個 USB 裝置。缺失、額外 USB 裝置、重複橋接器、可見儲存介面、媒體或 BSD 節點均拒絕。其他控制器的獨立裝置不列入七個裝置。不保存登錄樹、序號或輸入資料。無法辨別完全相同的實體替代品。健康狀態預檢不接受故障時橋接器消失或降至 USB 2 的路徑。

## 初始拓樸診斷

2026-12-24 舊版只回報 status=4 stage=0，未保留原始快照。當時未發出 Hub 描述符要求，error=0 不能用來推斷權限或硬體原因。若同意只診斷拓樸，以一般使用者執行一次 `./.build/HagibisHostPreflight --topology-only`。只讀一次 macOS IORegistry，使用與完整預檢相同的驗證，不繫結 Hub 查詢介面，不發出 USB 要求。成功顯示 descriptors=notQueried 並退出 0，不會接續完整預檢。

所有模式皆保留第一個失敗條件。reason 為固定標籤，location 是相關 USB 位置（0 表示沒有單一位置），數值比對可另列 expected、actual。unavailable 表示屬性缺失或無法解析。captureError 是讀取登錄樹時的 IOKit 錯誤，與描述符要求的 error 分開。絕不輸出序號、物件 ID 或 BSD 名稱。

| 類別 | 原因示例及解讀 |
|---|---|
| 讀取 | controllerLookup、childIterator、registryIdentity、depthLimit、nodeLimit、noController，依序區分查找、走訪、身分、深度、節點上限及空集合 |
| 路徑 | bridgeCount、missingDeviceLocation、splitController、rootPortClass、rootPortLocation、deviceParentMismatch |
| 裝置 | vendor、product、speed、revision、hubClass、missingDriver、driverGeneration |
| 埠 | port、usbPortNumber、portGeneration、portLocation、portLayout、portStatusMask（只比較 0xf800 遮罩） |
| 下游 | mouseProtocol、missingHID、missingInterface5、bridgeInterfaceClass、storageClass、media、bsdNode、deviceCount |
| 再核對 | 完整預檢查詢前後若拓樸無效保留具體原因，若兩次都有效但身分不同則回報 identityChanged |

離線合成範例 `reason=rootPortLocation location=0x00100000 expected=0x100000 actual=unavailable` 表示已找到裝置但根埠位置屬性無法核對。這不是上次實機拒收原因。48 種無效快照均核對首因及零次描述符呼叫。

## 完整實機查詢

須先取得當次同意。接線保持不變，避免同時傳檔、更新韌體或執行重連。一般使用者只執行一次 `./.build/HagibisHostPreflight --read-once`。不使用 sudo。先核對快照，再於兩筆要求各自前後核對物件身分。兩次請求都是 Hub 類別、裝置到主機、GET_DESCRIPTOR，固定 0xA0 / 6 / wIndex 0。按 registry ID 綁定，送出前再次檢查 VID、PID、位置和請求。不獨占，不重試。兩個逾時欄位各 2000 ms，整體 alarm 15 秒。

1. 5420 使用 0x2900，依登錄埠數計算含兩個點陣欄位的長度。
2. 0420 使用 0x2A00，固定 12 bytes。核對實收長度、類別、埠數、保留位元及解碼延遲。

根據 macOS SDK AppleUSBDefinitions.h 的 IOUSB20HubDescriptor、IOUSBSuperSpeedHubDescriptor 及 USB 2.0 §11.23.2.1、USB 3.0 §10.13.2.1，取 wHubCharacteristics 低兩位。individual 為宣告逐埠切換，ganged 為整組切換，reservedOrLegacy 則不判定為逐埠。兩邊均宣告 individual 也不能證明第 3 埠實際切斷 VBUS，不能當作重置授權。整個主 Host 若中斷，Logitech 接收器也可能離線。

完整預檢退出碼 0 只表示兩份描述符解析完成，2 參數不合，3 身分不合，4 初始拓樸不符或讀取失敗，5 後續快照不符，6 裝置介面或查詢錯誤，7 描述符不符。stage 0、1、2 對應初始、5420、0420。任一錯誤即停，整批不發布供電結論。實機 IOKit 屬性、權限及供電模式仍須當次量測。

## 儲存介面唯讀診斷

2026-12-24 前次拓樸診斷回報 storageClass @00233000。這只表示該位置的裝置或介面類別為 8，不能據此認定是內建虛擬光碟。取得當次同意後才以一般使用者執行一次 `./.build/HagibisHostPreflight --storage-only`。只讀一次 IORegistry 樹，必要時用 getfsstat(MNT_NOWAIT) 比對本機已快取掛載表。不向 Hub 或儲存裝置發要求，不開啟磁碟、不讀檔、不掛載或卸載、不查供電、不重置。

沿用 topologyOnly 的原始判定和退出碼。只有首因為目標位置的 storageClass、media、bsdNode 才分析同一份快照。核對唯一橋接器、位置、修訂版、速度、供應商介面 5 和拒收節點歸屬，遇到額外子 USB 裝置不做歸屬推斷。觀察報告不代表完整拓樸通過。即使觀察到唯讀光碟仍退出 4，results=discarded 指供電結果，絕不接續完整預檢。若本次未重現，storage=notAttributed 不代表沒有磁碟。

- deviceClass 和 storageInterfaces 區分裝置與類別 08 介面。列出介面編號、子類別與協定，不由 USB 類別直接推定媒體種類。
- opticalEvidence 取自光碟驅動、光碟媒體或 SCSI Peripheral Device Type 5，directAccessEvidence 取自類型 0。blockDevices 為 IOBlockStorageDevice 節點數。即使同時有光碟和 USB 複合介面證據，仍不能由登錄資訊證實韌體模擬、實體光碟或 Windows 端用途。
- mediaNodes 包含整碟和分割區，wholeConfirmed 是 Whole 為真的節點數，不代表實體硬碟數。writableConfirmed 和 writableUnknown 分列 Writable 為真與缺失。沒有媒體節點不等於電路板上沒有儲存空間。
- directMounts 只計算與該分支 IOMedia 的 BSD 名稱完全相符的 /dev/disk 來源，rwMounts 為其中未設唯讀旗標者。名稱只在記憶體比對，不輸出名稱、路徑、卷標或序號。mountTable=unknown、unmappedMedia、bsdOutsideMedia、間接映射（如 APFS 合成卷）或取樣期間變動都可能使掛載比對不完整。零筆只代表沒有直接匹配證據，不能作為安全斷電依據。
