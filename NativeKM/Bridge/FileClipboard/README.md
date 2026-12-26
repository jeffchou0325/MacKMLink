# NativeKM 檔案剪貼簿協定筆記

2026-12-21。本目錄以 Mac x86_64 原廠程式及合成資料進行離線分析。Continuous 已實測單次 Sample.txt，詳見文末。

## 複製時送什麼

Mac Finder 複製後，KMClipboard 的檔案轉換器讀取 NSFilenamesPboardType 清單，逐項取得路徑及屬性。每一個選取項目產生一個 Line。單純複製時的這份清單只有中繼資料，沒有一般檔案內容。下面是依組裝程式重建的結構，省略實值；欄位由字典產生，不依賴兄弟節點順序。外層是兩個相鄰的 XML 元素。

```xml
<ExtraXmlCommand>HookAppService</ExtraXmlCommand>
<ExtraXmlParam>
  <OTIMSG>
    <NP_Cmd>Cmd_Transfer_Clipboard</NP_Cmd>
    <NP_Up_Notice_NamePipe_Name>\\.\pipe\OTI_ClipboardAgent</NP_Up_Notice_NamePipe_Name>
    <Param_Clipboard_Info_2>
      <OTIMSG>
        <CB_Format_Type>CB_Format_File</CB_Format_Type>
        <NodeInfoList>
          <Line><NodeInfo>…</NodeInfo></Line>
        </NodeInfoList>
      </OTIMSG>
    </Param_Clipboard_Info_2>
  </OTIMSG>
</ExtraXmlParam>
```

Mac 發送的 XmlPacketCommand 是 0x39、4 bytes 大端 UTF-8 位元組數、XML。NodeInfo 是 0x338（824）bytes 的記錄，每個 byte 高半位元組在前，轉成 1,648 個大寫十六進位字元。接收端以 NodeInfoList 裡的 Line 計數。這個數量與貼上時的批次下載數量分開處理。

### Mac 剪貼簿產生的單項記錄

| 偏移 | bytes | 從原廠程式讀到的用途 |
|---|---:|---|
| 0x000 | 260 | ASCII 路徑欄，NSString encoding 1 |
| 0x104 | 520 | UTF-16 路徑欄，encoding 10，本機 getCString 寫成 LE，無 BOM |
| 0x30C、0x314、0x31C | 各 8 | 三個 FILETIME 時間值，依 fstat 欄位及 NSFileModificationDate 判讀為建立、存取、修改 |
| 0x324、0x328 | 各 4 | 檔案大小高 32 位、低 32 位，兩個字各自為 LE |
| 0x32C、0x330 | 各 4 | 是否為目錄、此分支寫 0 |
| 0x334 | 4 | 屬性旗標，目錄 0x10，符號連結分支 0x10000 |

Mac 剪貼簿分支先做 NFC，把每個 / 換成反斜線，再在最前面加 /。例如 `/Demo/A B.txt` 成為 `/\Demo\A B.txt`。這會透露完整來源路徑。daemon 的 buildRemoteFileListXML: 是另一條分支，取 fullPath 並依對端類型決定分隔符處理，不可將兩者混用。原廠的清單沒有把路徑轉成可安全使用的本機授權。

本機 Foundation 測得 ASCII 及 UTF-16 欄各可容納 259 個對應單位加終止零，260 個單位回傳失敗。中文及 emoji 在 ASCII 轉換失敗，失敗緩衝區可能有部分資料；原廠此處未見檢查兩次回傳值。不可用失敗欄位猜路徑。KMClipboard 收件端 ConvertCNIToLLD 取 0x104 欄，轉入內部 0x228 bytes 記錄；這個內部長度不是 NodeInfo 長度。daemon 對 Windows 類型走 stringWithOtiUnicodeData: 的 LE 分支，以反斜線取檔名。這描述 Mac 的預期，Windows 實際發出的填充、長度、非 ASCII 相容性均待查。

## Finder 貼上與下載

收到檔案通知後，Mac 原廠轉換器讀取清單，交給 ClipboardHandlerNotifyFileCopyToClipboard。DragDropView 把暫存佔位檔 .SKMClipboardFileOfPaste 放進檔名清單，另設 NSPboardTypeSKM、NSPboardTypeSKMFile。可見的 Kqueue 分支偵測貼上位置出現佔位檔，呼叫 StartDownloadForPasteOperation:。另有 MonitorPasteFileInFinder 分支，尚未確認目前系統執行哪一條。這是原廠的做法，離線測試沒有建立佔位檔或監控 Finder。

貼上處理沿用 namesOfPromisedFilesDroppedAtDestination:，經 deferDownloadPromisedFile、handleDownloadPromisedFile、directoryItemSKMWrappers 到 downloadPaths:toLocal:。一般檔案走 downloadFiles:withMultiSession:fromReceiveThread:，資料夾另走 downloadDirs:。因此只能確認 Mac 有貼上後要求下載的路徑；Windows 檔案總管是否在 Ctrl+V 才要求內容尚未確認。

Mac 對 Windows 的 DownloadMultipleFile 編碼如下，數字以大端序排列，兩個長度都是編碼後的位元組數。

```text
0x10 | multiSessionID:u32 | count:u16
每項 fileID:u32 | sourceBytes:u16 | source | destinationBytes:u16 | destination
```

非空路徑經 NFC、UTF-16 去 BOM、逐碼元換序成 BE，若末尾尚無 NUL 則補 00 00。請求的目的欄可能帶有本機路徑。不要把清單的 UTF-16LE 直接複製到請求，也不可讓對端指定實際落盤位置。原廠共用下載程式及[既有圖片分析](../ImageClipboard/README.md)指出 0xA1 回覆、0xA3 分塊與 0xA7 完成。一般檔案的 Windows 回覆、零長度、多檔、取消與大檔邊界尚未驗證。特別是 Mac 收件 wrapper 0x21A36 將大小兩個字做 OR，未見高字左移，不能以此證明支援大於 4 GiB 的檔案。

## 安全界線與離線驗證

保留 FixedOffer 的精確參照比對、ReverseImageLink 的目錄與雙欄驗證。圖片白名單不適用一般檔案。未來送方只能回覆當次使用者選定且仍有效的項目，優先驗證合成代號能否取代真實來源路徑。收方只在本機選定位置建立新檔，拒絕跨目錄、連結、裝置路徑、資料流、重名覆寫與未授權要求。原廠另有 Param_Clipboard_Info_FileName 暫存清單和刪除命令，本次均不支援。不可記錄原始 XML、完整路徑或檔案內容。

在此目錄執行以下命令。只有合成常數，沒有實際收發或可接受外部輸入的解析器。

```sh
swift -warnings-as-errors -module-cache-path "${TMPDIR:-/tmp}/km-swift-cache" OfflineCheck.swift
```

檢查 Foundation 編碼、雙欄與合成請求逐 byte 比對、截斷與路徑變造拒絕、大小欄順序及兩項 XML 結構。合成模型無法證明 Windows 相容性。單檔模擬見下節，實機傳檔前須另行確認。

## 靜態證據索引

以 otool -ov、otool -tvV、nm 及本機 Mach-O 字串交叉核對，未載入或執行原廠函式。下列為相對映像基底的十六進位偏移。兩檔 SHA-256 與[圖片筆記](../ImageClipboard/README.md)所列相同。K 為 KMClipboard.dylib，G 為 GoBridgeDemonU3。

| 證據 | 位置 |
|---|---|
| 清單組裝、Line、十六進位 | K A820–ABEA、3CC4–3D5A、481C–4890、4BE6–4C9E、22260 |
| 複製路徑、屬性、另一條清單分支 | K AAC5、AFC6–B2AD；G 1209E–12573 |
| 外層封裝、暫存清單 | G 1F4B8–1F52F、C1A0–C28A；K BCD6–BE5E、C31A–C3C6 |
| 收件轉換、路徑解碼與 OS 判斷 | K B589–B955；G D798、21865–21CF4、25692–256E7、2A961–2A9A3 |
| 佔位檔、貼上與延後下載 | K B9A9–BA21、DFB3–E0D5、E82D–EA0C、EE3F–F065、F88F–FC8E |
| 一般檔案與資料夾分流、下載編碼 | G 1F3E3–1F49B、19C85–19F75、18DB2–191B2、8A21–8C91、253F9–254F8 |

## 2026-12-21 Mac → 模擬 Windows 單檔傳輸

從此目錄執行 `./build.sh`。先跑 OfflineCheck.swift，再用 Swift 編譯 SingleFile.swift、main.swift 和共用的 BridgeWire、PlainText、Bitmap、ImageWire。建置輸出位於暫存目錄。只使用記憶體中的合成 Sample.txt，不讀寫使用者檔案，不存取系統剪貼簿、USB 或原廠程式。

- TextFileOffer 以隨機 UUID 建立一次性參照，產生單列通知。模擬端從收到的框解析清單，核對完整固定外層、大小、旗標、ASCII 與 UTF-16LE，只有模擬貼上才回送 0x10。
- 本輪假設 Windows 採用[先前 BMP 觀察](../ImageClipboard/README.md)的小端序、全正斜線、無尾端 NUL、無目的欄。後續實測已確認此格式適用於固定 Sample.txt。只轉換本機代號，逐 byte 比對要求，不將對端資料當作檔案路徑。未知要求使此次傳輸失效。
- 回覆 0xA1 後由 TextFileOffer 按需產生 8 MiB 區塊與 256 KiB 外框，最後送 0xA7。MockDownload 依通知大小檢查各框序號、訊息、片段、檔案 ID、區塊序號、長度及工作階段。收到完成通知且逐 byte 比對原始合成內容相同才發布。測試端預先知道原文，此比對不能證明實機協定自行偵測內容損毀。
- 模擬時鐘以通知後 20 秒為整筆測例期限。逾時、取消或斷線後丟棄未送框與接收暫存，拒絕續送。這是離線模型的設定，沒有測量實際傳輸速率或 Windows 清理行為。

| 合成測例 | UTF-8 bytes | 0xA3 資料框數 |
|---|---:|---:|
| 中英文、emoji、組合字元與 CRLF | 26 | 1 |
| 扣除 17 bytes 標頭後恰好滿一框 | 262087 | 1 |
| 多框 | 624000 | 3 |
| 恰好一個區塊 | 8388608 | 33 |
| 跨區塊 | 8388633 | 34 |

另測未取得要求前禁止出資料、長度與通知變造、過期和跨次參照、10 種無效要求與 15 種中斷或損毀。最後一組包含兩種取消、斷線、逾時、重送要求、重複片、缺片、截斷、檔案 ID、區塊、長度、內容翻轉、工作階段、回覆與缺少完成通知。拒絕零長度及無法以協定序號完整傳送的宣告。大小高低字分開編碼，另測超過 32 MiB 與跨 4 GiB 的清單。固定測例入口仍只送出 26 bytes 的 Sample.txt。另有獨立的本機單檔選取入口。

## 2026-12-21 單次 Sample.txt 整合

[Continuous 操作說明](../Continuous/README.md#sample-file)。SampleFileLink 只建立 TextFileOffer(.small)。每次以獨立代號發布一列清單。OperationSlot 的單檔入口只接受該接頭建立的封包，限定單框、序號 3 到 6，依序為 0x39、0xA1、0xA3、0xA7。資料必須是固定 26 bytes。收件只允許一次與當次參照逐 byte 相符的 0x10，非零 session 與 file ID，不允許目的欄、附加資料或任意路徑。這是依 BMP 行為選擇的候選格式。Windows 若要求不同表示法就停止，不自動嘗試其他格式。

整合測試模擬完整登入與心跳。即時要求及第 119 秒要求均核對清單、識別碼、資料與結束框。另測無貼上、跨目錄、附加欄位、重送、取消、短讀、寫入卡住、管道拒絕、通知與完成框短寫。若通知回呼同時收到不合法的要求，停止且不提示貼上。模擬控制介面必須關閉，待處理操作必須清空。

### 2026-12-21 15:16 Windows 檔案總管貼上成功

本機紀錄 `logs/sample-file-20261221-151604-bm8O93`。Windows 送出 117 bytes 的 0x10 要求，通過一次性參照精確比對。Mac 完成 26 bytes 合成內容及結束框寫入，control close rc=0、trial status 0，腳本確認原廠 KMLink 重新接手。使用者確認貼上成功。未獨立逐 byte 核對 Windows 落盤內容，未測任意來源檔案或反向傳檔。後續實測仍須逐次確認。

## 2026-12-21 使用者選取單一檔案

[Continuous 單次操作](../Continuous/README.md#selected-file)使用 NSOpenPanel，無命令列路徑、剪貼簿來源或遠端讀檔介面。SelectedFile 以 O_NOFOLLOW_ANY 開啟單一來源，拒絕路徑中任何符號連結。透過同一描述符檢查一般檔案、連結數 1、非空且大小可表示，讀取前後比對大小、mtime、ctime 與連結數。只傳送選取時讀入的內容，使用者在 Mac 本機再次確認後才啟動 USB 連線；原檔後續改變不會重新讀取。

檔名限 1 至 200 個 ASCII 英文字母、數字、空格、句點、底線、連字號、半形括號或半形加號。拒絕開頭或結尾的點與空格、Windows 保留裝置名稱、路徑分隔符及冒號等。這是初版相容範圍，讓一次性代號與檔名同時符合原廠 ASCII 和 UTF-16LE 欄位。檔案內容不做轉碼。

SelectedPacket 依清單、回覆、各資料區塊的片段和完成框檢查順序，逐片比對已選內容。即使續片第一個位元組是 0xA7，也須等真正完成框的寫入回呼。Sample.txt 的原有入口仍使用獨立的固定內容檢查。Windows 只取得虛擬代號、檔名、大小及內容，不傳送本機來源目錄。檔名與內容仍可能含有敏感資訊。

離線使用獨立暫存目錄中的測例。涵蓋原檔改寫、偽造要求、中文與 emoji 內容、262088 bytes 跨框、8388608 bytes 區塊邊界、200 字元檔名、連結、FIFO、目錄、空檔、跨區塊與敏感內容不寫入程式紀錄。未測實際選檔視窗、Windows 落盤或貼上。

<a id="finder-copy"></a>
## 2026-12-21 Finder 單檔複製模式

[操作說明](../Continuous/README.md#finder-file)。新入口跳過 NSOpenPanel。記住提示前的 changeCount，只在偵測到新變更且 Finder 位於前景時處理單一 public.file-url。若另有 NSFilenamesPboardType，必須是唯一且與解析後路徑的 UTF-8 位元組相符的路徑。不從文字或舊檔名清單推測檔案。拒絕遠端主機、路徑穿越、編碼分隔符、NUL、私密或暫時性標記、回送標記及延遲交付項目。

前景狀態無法證明剪貼簿來源。程式在同一描述符上確認本機磁碟、一般單連結檔案與大小，保留 O_NOFOLLOW_ANY 及安全檔名限制。確認框顯示完整路徑與大小，按下傳送後才讀內容。取 URL、確認、讀取前後檢查剪貼簿版本，讀取期間檢查來源屬性。傳送使用私人暫存快照，每框按需讀取並比對。原有 Sample.txt、選檔與文字圖片模式仍分開。

離線測例涵蓋單項、複數、舊剪貼簿、非 Finder 前景、純文字路徑、雙欄不一致、標記、異常 URL、取消、剪貼簿變動及符號連結。以含空格的 ASCII 檔名和含中文、emoji 的內容做跨框傳輸。讀取後改寫來源，檢查模擬端仍收到原版本，且偽造參照不取得檔案。2026-12-21 16:40 新版已通過 Finder 來源檢查、本機確認及取檔要求驗證，Mac 完成寫入。詳見 [Finder 單檔實測](../Continuous/README.md#2026-12-21-1640-finder-單檔實測)。


本機單檔 ID 參照現在由 Core Foundation 解析，再對照原生參照、裝置號及 inode。即使替代檔名和內容相同，檔案身分不符也停止。詳見 [Finder 原生檔案參照](../Continuous/README.md#2026-12-21-finder-原生檔案參照)。

## Windows → Mac 單檔接收原型

[操作說明](../Continuous/README.md#reverse-file-confirm)。ReverseFileLink 使用既有握手、心跳和完成訊息驗證。Windows 的清單排列與封裝是依 Mac 原廠程式及先前圖片傳輸建立的假設。新版由使用者在 Mac 確認單一項目後才可要求下載，不同步資料夾、不刪除遠端來源、不執行命令。

- 單框 0x39，最多 8197 bytes。固定服務、命令、管道、CB_Format_File 及一個 824 bytes 的 NodeInfo。ASCII 和 UTF-16LE 欄位均須終止、補零且一致。來源接受不同深度的磁碟絕對路徑，逐段套用 SelectedFile.nameRefusal，只有末段檔名可使用半形加號。拒絕網路與裝置前綴、相對路徑、空段、點段、混合分隔符、保留名稱與替代資料流。檔案大小由兩個 LE 字組合，須非空且可完整定序，目錄和保留欄均為零。屬性只接受 0、0x20 或 0x80。
- 只有完整驗證並取得本機確認後才建立大端 0x10，單次隨機工作階段、單一檔案 ID、空目的欄。接收端核對 0xA1、0xA3、片段順序與長度，支援獨立資料或 0x3A 封裝。僅略過不含路徑的固定長度 0x37，完成仍須符合 0xA7 及工作階段。缺片、重送、取消、逾時、剪貼簿版本改變均不發布。[雙向單檔](../Continuous/README.md#binary-file)按原始位元組傳輸，不依副檔名或文字編碼篩選內容。模擬逐 byte 比對，線上格式沒有額外的端到端內容校驗。
- 確認下載後在 Mac 新建獨立私人目錄，只以再次驗證的末段檔名和排他建立方式寫入模式 0600 的暫存檔，不用對端路徑落盤。逐塊寫入，傳輸或發布失敗時嘗試移除本次暫存檔，成功則保留供 Finder 貼上。寫入剪貼簿使用 currentHostOnly 和回送標記。最終目的資料夾和同名衝突由使用者在 Finder 操作。

## 2026-12-22 中止下載時的對端通知（離線研究）

原廠 GoBridgeDemonU3 x86_64，SHA-256 `6f0c10fa76112718c31747b47696b2f3b61fc1444e2e47f62248acb0e5e925f7`。以下為 otool -ov 與 -tvV 的靜態結果，位址省略 0x100000000。沒有送出取消命令。

- `downloadFiles:withMultiSession:fromReceiveThread:` 相關路徑 0x19144–0x19199 建立 DownloadMultipleFile，設 multiSessionID 與清單。0x8C8C 設命令 0x10，0x8A3B 起編碼群組 ID 與檔案數。NativeKM 的 ReverseFileLink.Request 也用 0x10，數量 1，群組 session 與檔案 session+1 分開。
- `stopDownload` 的 0x1C64D 設旗標。0x1425E 的 receiveDownloadFileData: 由檔案 ID 查 rxMultiSessionIDfromSessionID:，再查該旗標。停止且找到群組時 0x143AB–0x143F2 建立 DownloadMultipleFileAbort，以群組 ID、錯誤碼 0 呼叫 doCommand。無群組的分支 0x144E8–0x14532 用 DownloadFileAbort 及檔案 ID。不能單憑只有一個檔案就選後者。
- 0x45B5、0x9410、0x94EB、0x963D 指向 0x11、四位元組大端群組 ID、四位元組大端錯誤碼。0x8765、0x8840、0x8992 對應 0x0F 與檔案 ID。0x26265、0x262E4 顯示一般命令封裝與 OTi_SendData。0x27B71–0x27BD4 及 0x20B63 顯示 Mac 端收到群組取消後以 multiSessionID 更新停止狀態。未驗證 Windows 的收件實作，使用者取消與協定錯誤是否應使用相同錯誤碼也未定。
- NativeKM 的 ReverseFileLink.finish、Monitor 清理段和 USBTransport.cancel 只中止本機未完成作業及清掉暫存。當時的取消測例只涵蓋接收拒絕或中止。後續新增[主動取消模擬](../Continuous/README.md)，實機入口仍不主動送出取消。12/22 六份含 `Reverse file request sent once` 的測試摘要中，兩份成功，15:47、16:09、16:15 三次中止後原廠仍重新登入，16:26 跨塊 order 中止後發生控制交易逾時及裝置移除。缺少取消通知不足以單獨解釋失效，也不能排除對端仍送資料的時序影響。
- 尚缺同時段 Windows 傳送佇列、橋接端狀態和可比對的取消結果。取消只能在尚有有效工作階段及可用通道時研究，無法藉此恢復已消失的裝置。先分辨跨塊 order 的實際首因，禁止將無效框的 ID 當成取消目標。
