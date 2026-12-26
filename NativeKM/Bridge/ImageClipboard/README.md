# NativeKM 影像剪貼簿離線原型

2026-12-17。從此目錄執行 `./build.sh`。只接受程式產生的測試資料。測試執行檔位於建置暫存目錄，沒有輸入檔選項、實機入口或系統剪貼簿接頭。影像與模擬傳輸物件只放在記憶體。不需要連接 Hub，也不啟動原廠程式。

## 本機原廠程式的證據

以 otool、nm 及字串常數靜態檢查，沒有執行原廠函式。偏移依 x86_64 的映像基底表示。KMClipboard.dylib 的 SHA-256 為 1682df8da2d436846538f58416da43e98cf7119e6a6a02172b4b311286d8c8b8，GoBridgeDemonU3 為 6f0c10fa76112718c31747b47696b2f3b61fc1444e2e47f62248acb0e5e925f7。

| 來源與偏移 | 觀察 |
|---|---|
| KMClipboard 0x10799–0x1089e、0x9d1e–0xa057 | Apple TIFF Format 讀取 TIFF 及影像，使用 CBContent.tmp 與 CBBitmapContent.tmp。Cmd_Transfer_Clipboard 的 Param_Clipboard_Info_2 內有 CB_Format_Type、CP_Content_Text、CP_Content_ImageFile、CP_Content_Bitmap_ImageFile |
| KMClipboard 0xa155–0xa299 | 建立每色 8 位元、3 色、無透明度的影像，反向複製列，使用 NSBitmapImageRep 檔案類型 1（本機 AppKit SDK 的 BMP），另修改偏移 22 起的欄位 |
| KMClipboard 0x12959、0x12b8f–0x12d98 | CB_Format_DIB 取出 CP_Content_Bitmap_ImageFile，轉換參照、要求下載、以 NSImage 開啟並轉成 TIFF。原廠也有要求刪除來源暫存檔的路徑，本工具沒有實作遠端刪除 |
| KMClipboard 0x12eb8、0x13185、0x13544 | 通知中的路徑以 UTF-16LE 十六進位表示。下載命令的 stringToOTiUnicodeData 轉到 UTF-16BE，尾端補零 |
| GoBridgeDemonU3 0x19378–0x19462、0x19144–0x191c6、0x8a03–0x8c8c | 剪貼簿下載交給 DownloadMultipleFile，命令 0x10，帶工作階段、檔案 ID、來源及目的欄位 |
| GoBridgeDemonU3 0xd871–0xd8b8、0x26478–0x265d4、0x1cfa1–0x1d116 | DownloadFileData 為 0xA3，資料上限 8 MiB。17 bytes 標頭含命令及四個大端 32 位元欄位，分別為檔案 ID、區塊總數、從 1 起算的區塊序號及長度。外層 Fragment 的索引則從 0 起算 |

## 原型範圍及限制

- `Bitmap.swift` 處理未壓縮 BITMAPINFOHEADER、BMP 或裸 DIB、24 位元 BGR 和 32 位元 BGRX、上下兩種列方向與四位元組列對齊。用標準的有號 32 位元高度表示方向，不照搬原廠跨欄位的 8 bytes 修改。32 位元的保留位元組不視為 alpha。僅支援寬高各不超過 8192，總像素不超過 16777216。
- `ImageWire.swift` 處理 0x39 通知、0x10 模擬要求、0xA3 分塊和既有 256 KiB 資料框。原型僅識別三個固定測試代號，固定圖片工具另加當次隨機識別碼。封包不能決定本機路徑。沒有讀檔、寫圖、列目錄、回覆任意檔案或刪除檔案。每個物件上限 32 MiB，拒絕缺片、重複序號、錯誤工作階段和長度不符。首尾相同不保證內文未損毀，離線以原始資料及像素逐一比對。
- `ImageExchange.swift` 只在完整接收且解碼成功後替換模擬剪貼簿。取回的圖片不會觸發回送。一次性物件交付後釋放，若本機另有新複製的圖片就拒絕覆蓋。這是本原型的保護行為。
- 透明 PNG 及 TIFF 路徑可保留測試圖的 alpha，BMP 副本採白底合成。此白底是工程選擇，並未從原廠程式證實。測試用的路徑、空文字欄、空目的欄、工作階段配置、Windows 端格式與交換順序仍是模型假設。未取得 Windows 端實際圖片封包。
- 這是獨立的離線目標。既有文字同步工具仍略過圖片。獨立目標不支援實機或任意檔案共享。另有 Continuous 固定圖模式，見下節。任何實機測試或真實圖片與剪貼簿存取之前，須另行確認。

## 離線結果

2026-12-17 本機 ARM64 建置通過 99 項影像、封包與傳輸檢查，另通過 16 項雙向模擬剪貼簿檢查，共 115 項。使用程式繪製的非對稱圖形及手工定義的 2×2 DIB，沒有讀取本機圖片。

- 517×257 合成畫面經 PNG 解碼、TIFF、24 位元 BMP 往返，逐像素一致。另用 ImageIO 獨立解碼 BMP，核對顏色與方向。
- 2049×1081、8859916 bytes 的 32 位元 DIB 跨兩個檔案區塊、35 個 USB 模擬資料框，以逆序交付後重組，位元組與像素都一致。
- 故意注入截斷、錯誤參照、重複、遺失及檔案 ID 不符等異常。模擬取圖失敗保留接收端原圖。測試只驗證模型內的操作，並未測試兩台電腦間的實際圖片傳輸。

## 2026-12-17 固定測試圖下載

[合成圖預覽](Generated-Preview.png) 僅供人工比對，從產生器的 517×257 BMP 經 ImageIO 解碼再輸出 PNG。工具不讀取此 PNG。真正傳送來源只能是 FixedOffer.init 在記憶體自行生成的同一圖樣。

原廠 GoBridgeDemonU3 的 0x27ad7–0x27b48 先排入下載命令，以 ResponseResult 回覆要求、multiSessionID 和結果 0，再呼叫 startDownload。0x1d413–0x1d458 送 DownloadMultiFileFinished，0xed3d–0xede6 對應 0xA7 加大端工作階段 ID。0x0F、0x11 是兩種取消命令。這些是本機靜態證據，當時尚未取得 Windows 的實際下載要求。

固定圖模式以 Windows 先發登入。送出一筆 0x39 圖片通知，等候一批 0x10 下載要求。單一要求最多包含兩種不同格式，來源必須逐位元組符合當次虛擬代號，檔案 ID 非零且不同，工作階段非零，Windows 小端序要求省略目的欄位，大端序要求保留長度為零的目的欄位。驗完整批後才回覆 0xA1、0xA3 資料框和 0xA7 完成通知。固定圖小於單一檔案分塊上限，可能跨多個 256 KiB USB 框。只在首片解讀命令。全程不解析任意路徑、不存取遠端指名的本機檔案、不執行遠端刪除。代號是隨機 UUID，關閉即失效。只有影像工具本身產生的 Packet 可交給此發送入口。

目前以 34 bytes 的成功回覆、依請求端序選擇 UTF-16LE 或 UTF-16BE 代號及單批次為候選格式。Windows BMP 可使用下方 21:28 實測的全正斜線且無結尾零格式，既有格式仍須結尾零。若實際 Windows 使用另一種路徑表示、非空目的欄、分開要求兩種檔案或單檔 0x0B，可能無法貼上；不會為了相容性而放開路徑。USB 寫入期限 10 秒，等待下載要求 20 秒，握手後傳輸階段上限 60 秒，最後一框寫入成功後另觀察 120 秒。不重送。

### 重現

- 本目錄 `./build.sh` 共 751 項離線檢查，含原有 115 項、177 項通知與拒收等檢查，174 項 Windows 格式檢查、153 項代號差異檢查及 132 項 XML 檢查。
- ../Continuous 執行 `./build.sh` 包含 22 個固定圖片情境；`./Heartbeat30 --simulate-image` 可觀察完整模擬握手和 BMP 下載。BMP、TIFF、同批兩種格式均由模擬接收端重組並逐像素比對。其他情境涵蓋登入拒絕、未要求下載、Pipe 不可用、混合非法要求、省略目的欄位、小端序數值、重播、取消、短寫、寫入逾時。
- 離線驗證階段未測實機。必須另經使用者同意才在 ../Continuous 執行 `zsh -f image-trial.zsh --live-fixed-image-once`。這個模式不讀寫 Mac 系統剪貼簿，Windows 原廠程式可能覆蓋 Windows 剪貼簿、產生暫存檔或同步至歷程。請先保留需要的內容，開啟空白小畫家，停止其他傳檔。Windows 實際貼上正確圖片才能判定實機成功。

## 2026-12-17 21:09:37 台北時間，首次固定圖片實測

本機紀錄 `logs/fixed-image-20261217-210930-flWPRO`。雙向登入通過，圖片通知 0x39 寫入完成。收到 0x10 下載要求，FixedOffer.receive 回報 invalidRequest，未進入確認、圖片資料或完成通知的傳送階段。多個欄位共用同一錯誤，未保留要求原文，不能定位到單一欄位。控制介面正常釋放，Mac 原廠背景程序重新取得同一裝置。下一輪應只加入欄位級拒收原因，保持精確代號比對，不記錄來源或目的路徑。

## 2026-12-17 固定圖片下載欄位診斷（修正前）

原廠 GoBridgeDemonU3 的 DownloadMultipleFile.initFromData: 依 remoteIsBigEndian 處理數值，0x10 分支在 remoteIsMacintosh 回傳 false 時跳過目的欄位。上次 Windows 封包是否符合這種排列尚待實測。

診斷列出 session 與檔案數的兩種端序解讀、來源與目的宣告長度、編碼線索、當次代號與結尾零比對、首個拒收欄位。encodingHint 依零位元組位置估計，非編碼證明。當大端序數量不合法而小端序為 1 或 2 時，只額外探測第一筆。若有多筆且目的長度被省略，下一筆 ID 的前兩個位元組可能被當成長度，須交叉檢查後續欄位。代號與路徑原文不輸出。驗收條件仍為大端序數值、當次 UTF-16BE 代號含結尾零、明確的零長度目的欄位。整批通過才可回覆。

離線執行兩組 build.sh 及 --simulate-image，模擬正常 BMP 完成 5 框寫入。省略目的欄位及小端序數值案例均只寫入通知，分別拒於 file[0].destinationLength.truncated 及 fileCount。該版的實機結果見下節。

## 2026-12-17 Windows 下載解析修正

21:17:55 的紀錄 `logs/fixed-image-20261217-211749-7im7b1` 顯示 countBE=256、countLE=1、sourceBytes=114、encodingHint=UTF16LE、token=none，來源之後無剩餘資料。修正前用合成封包重現 fileCount 拒收，沒有保留或重播真實路徑。

FixedOffer 依 1 或 2 筆的互斥編碼選擇整批端序。Windows 要求用小端序解讀工作階段、數量、檔案 ID 和長度，每筆來源後直接接下一筆或結束，不容許尾隨資料。Mac 回覆沿用大端序。只接受當次產生的 TIFF 和 BMP，整批通過才回覆。

完整 BMP 代號 57 個 UTF-16 單元加結尾零共 116 bytes。若僅去掉開頭的 / 且保留結尾零，則為 114 bytes。單純移除結尾零也會得到 114 bytes，但先前診斷已比對完整未加零代號，結果為 none。當時小端序額外允許的唯一變體是程式對本次 BMP 代號預算的無首斜線版本，保留反斜線、完整 UUID、檔名及結尾零，逐位元組比較。未對輸入做路徑正規化。實機若記錄 token=LE-bitmap-no-leading-slash 才能確認此推測。

## 2026-12-17 代號差異診斷

21:23 的實測紀錄 `logs/fixed-image-20261217-212324-9PSS5O` 顯示 Windows 一筆小端序要求、114 bytes、無目的欄位，拒於 file[0].sourceToken。當次 token=none，單獨移除開頭斜線無法解釋差異。未保留原始代號，不能由這份紀錄推回具體字元。

精確比對未命中時，FixedOffer.tokenDifference 在已驗證長度的區段中依要求端序讀取 UTF-16 單元，只回傳分類文字。trailingNUL 是尾端零單元個數，leading 和 separator 分別表示起始斜線組合與 UUID 後的分隔方向。marker、uuid、bitmap 和 original 只顯示比對結果，例如 exact、caseOnly、different。無法辨認標記時 UUID 為 unknown。奇數長度、內嵌零或非 ASCII 只報格式異常，不推測內容。診斷不記錄路徑、UUID 值、原始位元組或其雜湊，也不參與授權。

離線模擬 windowsDifference 使用同長度的合成 BMP 代號，同時改變斜線及檔名大小寫。此情境只用來重現拒收階段，不能證明 Windows 實際做了相同轉換。

## 2026-12-17 Windows BMP 全正斜線代號

21:28 實測紀錄 `logs/fixed-image-20261217-212847-LQ24CN` 顯示 114 bytes、leading=forwardForward、separator=forward、trailingNUL=0，標記、UUID 和 BMP 檔名均為 exact。修正前，以獨立合成的 114 bytes 要求重現同樣的差異分類及 file[0].sourceToken 拒收。

FixedOffer.matchEntry 僅對小端序的 macBitmap 增加一種精確比對。程式把當次本機產生代號中的反斜線換為正斜線，保留開頭兩個正斜線、完整 UUID 及大小寫，編成不含結尾零的 UTF-16LE。收到的位元組不得有任何增減或差異。命中時只記錄 token=LE-bitmap-forward-no-nul。比對結果只指向當次記憶體中的合成 BMP，沒有新增檔案存取。TIFF 及大端序規則不變。

`--simulate-image` 使用 windowsObserved，從模擬通知重建要求，驗證回覆、重組 BMP、逐像素比對及完成通知。實機仍須另外確認。

## 2026-12-17 圖片傳輸後的回覆診斷

21:34 的紀錄 `logs/fixed-image-20261217-213456-yZ1igj` 顯示代號命中、5 框 USB 寫入完成，使用者回報在小畫家按 Ctrl+V 無反應。舊版只觀察約 5 秒，沒有保留足以判斷後續回覆的命令摘要，無法回推失敗原因。

新版沿用同一次登入。從最後一框 0xA7 的成功寫入回呼起算 120 秒，保留心跳雙向收發與廠商程序檢查。資料通道只接收，不因重播、取消或錯誤而新增下載或回覆。Pipe 4 心跳中斷與 Pipe 3 寫入停滯仍各自於 2 秒警告、10 秒中止。登出、重新登入、USB 錯誤等仍可提前終止。傳輸階段原有 60 秒上限不占用後續觀察時間。

- `Image IN phase=transfer` 與 `phase=post elapsedMs=...` 區分傳輸期間與最後寫入後的資料。以主機回呼時間為準，未量測實體匯流排到達時間。
- 只記錄標頭、命令編號及已知分類。完整單框 0xA1 依長度列出 request、result、sessionLE、errorLE。後兩欄依 Windows 小端序解析，不將未知錯誤碼硬套系統錯誤訊息。其他命令保留編號，XML 白名單見下節。續片不當作新命令，不重組或保存內容、路徑或錯誤文字。
- `Image observation complete` 的 frames 是收到的資料框數，含不完整或無效框。0 框只代表觀察期間未看到資料回呼。寫入完成或收到零結果碼都不足以確認 Windows 剪貼簿成功。

## 2026-12-17 圖片模式 XML 診斷

21:45 的紀錄 `logs/fixed-image-20261217-214551-WCtZ26` 顯示下載前有 148 bytes 的 XML，最後一框完成後第 27 與 38 毫秒各收到 149、516 bytes 的 XML。使用者回報小畫家仍未貼出圖片。舊紀錄無命令名稱，不能從長度推斷內容或成敗。

圖片模式在登入後的傳輸及 120 秒觀察期間，僅對標頭有效、完整單框的 0x39 進行記憶體內辨識。XML 內容上限 8192 bytes，超限只標 sizeLimit。沿用長度與編碼檢查，拒絕 DTD、實體宣告與過深結構，不解析外部實體。只回傳本機白名單標籤、受限數值或固定分類。未知或重複命令不輸出名稱。沒有 XML 原文、路徑、剪貼簿文字或錯誤文字寫入紀錄。診斷不執行命令，包含 Cmd_Delete_Src_Temp_File。

- GoBridgeDemonU3 的 0x1f0a0–0x1f121 與 0x1f168–0x1f183 顯示 Cmd_Replay_Bridge_Block_Status 與 Param_Remote_Bridge_Blocked 的關聯。只接受 0 或 1，支援 Param_Sync_Running_Info 下的 OTIMSG。欄位不明或重複時不推定狀態。
- ErrorCode 與 errorCode 是候選 XML 欄位，尚未證實 Windows 使用這些名稱。限已辨識命令的直接欄位，只接受 UInt32 十進位或 0x 十六進位，統一輸出十六進位。未收到該欄位不等於錯誤碼為零。二進位 0xA1 的 errorLE 獨立記錄。
- xmlFollowup 模擬狀態查詢、狀態回覆、暫存檔刪除要求及第 119 秒的剪貼簿命令。要求不增加 USB 寫入，且不回顯測試中的私密字串。實機須另經確認。

## 2026-12-17 連線期間的貼上測試

21:55 實測紀錄 `logs/fixed-image-20261217-215542-s7t9ut` 顯示傳輸後收到 Cmd_Delete_Src_Temp_File，沒有執行刪除。使用者回報測試結束後仍無法貼上。此命令不能證明圖片已進入 Windows 剪貼簿。

新版本在 0xA7 完整寫入回呼後立即輸出一次 `IMAGE_PASTE_READY seconds=120` 並刷新標準輸出。提示代表 Mac 寫入完成，Windows 仍需驗證。從該回呼起保持心跳和唯讀診斷 120 秒。若傳輸未完成不提示，若心跳逾時或裝置中斷則仍會提前停止。連線結束才交還原廠程式。測試時請在收到提示後立刻用 Windows 本機鍵盤或滑鼠在空白小畫家貼上，不用等原廠程式恢復。

在 ../Continuous 使用 `zsh -f image-trial.zsh --simulate-image` 可驗證時間與輸出順序，不會連接 USB、發送系統通知、啟停原廠程式或讀寫剪貼簿。

## 2026-12-18 Mac 傳往 Windows 的正高度 BMP

依 [IMG-J04 離線分析](OfflineHeader/README.md)，固定圖傳送與離線 Mac 模擬都改用 `Bitmap.encode(topDown:false)`。517×257 的 24 位元 BMP 使用高度 +257，像素從最下列開始儲存，每列 1552 bytes（含 1 byte 填充），檔案大小 398918 bytes。反向 Windows DIB 與 TIFF 原圖不變。未改動登入、心跳、XML、代號驗證、下載命令與 120 秒觀察。

`./build.sh` 的 winExact 測例從 FixedOffer 取得兩個資料框，核對高度、planes、bpp、其餘標頭及每列含填充的位元組，再以 Bitmap.decode 和 ImageIO 逐像素比對。另檢查 0xA1、0xA7 與總框數。Continuous 模擬端也檢查重組後的正高度。離線結果無法證明 Windows 實際貼上成功，實機須另行取得確認。

## 2026-12-18 IMG-J05B 正高度固定圖實測

上一輪 IMG-J05 未傳圖，不計入結果。本輪本機紀錄 `logs/fixed-image-20261218-082023-cKMbx6` 顯示 Windows 下載一筆 BMP，Mac 共寫入 5 框，最後一框完成於 00:20:42.044 UTC。心跳警告均恢復，完成 120 秒觀察，控制介面關閉成功。測試腳本確認原廠 KMLink 重新接手。

[Windows 端回報](https://github.com/jeffchou0325/MacKMLink/issues/7#issuecomment-7825633633)於 00:20:42.139 UTC 觀察到 SmartData 持有剪貼簿，CF_BITMAP、CF_DIB 與 CF_DIBV5 可用，未見 PNG。兩機時鐘未校正，95 ms 差值不代表傳輸延遲。連線期間小畫家貼上一次，選取區 517×257，色塊、漸層及方向符合預覽。此結果支持保留正高度與反轉列序。僅驗證單次固定圖，不涵蓋任意截圖、PowerPoint、反向圖片或長期穩定度。

## 2026-12-18 IMG-J06 PowerPoint 實測

本機紀錄 `logs/fixed-image-20261218-082833-bSLt8e` 顯示同一張 517×257 正高度 BMP 傳送一次，最後一框於 00:28:50.096 UTC 完成。初期心跳警告均恢復，後續觀察滿 120 秒，控制介面正常關閉，腳本確認原廠 KMLink 接手。

[Windows 回報](https://github.com/jeffchou0325/MacKMLink/issues/7#issuecomment-7825782353)於 00:28:50.187 UTC 觀察到 SmartData 持有剪貼簿，CF_BITMAP、CF_DIB、CF_DIBV5 可用，未見 PNG。兩機時鐘未校正。連線中在空白 PowerPoint 投影片貼上一次，出現可選取的 13.68 × 6.8 公分圖片，色塊、漸層和方向符合預覽。簡報未存檔。工具仍顯示小畫家提示，本輪以 Windows 的 PowerPoint 操作回報為準。尚未驗證任意截圖、反向圖片或連續同步。
