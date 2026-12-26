# NativeKM Windows WinUSB 通訊核心與 Mac 雙端測試

本目錄以 darkroom-win 和 Mac 經 Hagibis 橋接，驗證 USB 層。Windows 用 MSVC x64 和 Windows SDK 建置，Mac 用現有 BridgeWire、Heartbeat 的傳輸與安全檢查。W1 驗證原始資料往返，W2 增加雙端 NativeKM 專用登入和登出。W1、W2 均不操作 HID。W3 只有明確使用 switch 且取得實體桌面同意後，才會把 Mac 前景控制窗收到的鍵鼠事件交給橋接器。以上模式皆不存取剪貼簿或提供任意檔案傳輸入口。

## 入口

從本目錄執行。所有遠端模式限定 darkroom-win、遵守使用時段、查核當日隔離 PASS、取得既有 Mac Reconnect 鎖。若當天尚未檢查，先依 darkroom-win 操作文件處理，工具不自動校時或改設定。Windows 需要已存在的 WinUSB、MSVC x64、Windows SDK、vswhere，Mac 需要 Swift、Python 3 和 darkroom-ps。Windows 版本首輪使用 VS 2019 16.11。未測標準權限帳戶。

| 指令 | 範圍 |
|---|---|
| `./build-mac.sh` | 本機離線建置、Wire 與描述符測試、12 個模擬傳輸案例 |
| `python3 pair.py build` | Mac 離線建置，在 Windows 使用者目錄 NativeKM-W1 下建立獨立 run 目錄，透過 scp 傳來源，比對 SHA-256，編譯、跑離線測試及雙端合成向量 |
| `python3 pair.py vectors` | 用已建置版本透過 SCP 交換固定大小的合成檔案，Swift 和 C++ 各自產生與驗證內容，另測過期回覆。這項測試不接觸 USB |
| `python3 pair.py inspect` | Windows 唯讀 PnP、連接資訊與裝置設定描述符。未查供電，不啟動 WinUSB 資料傳輸 |
| `python3 pair.py open-check` | Windows 原廠不在時獨占開啟 MI_05，驗證 WinUSB 目前端點後釋放 |
| `python3 pair.py usb` | 兩端原廠都已退出時測試一輪真正 USB 往返 |
| `python3 pair.py regress` | 串行執行五輪 USB，任一輪失敗即停 |

Windows 各 run 下保留已建置執行檔、來源與合成向量，Mac 的 .build/pair 記錄選定的目錄及雜湊。不要把 SCP 合成檔的成功列為 USB 成功。框架不會代為結束或重新啟動原廠程式。兩端本機鍵鼠應可獨立操作。不得藉本工具重置、斷電、安裝驅動或改系統設定。

## W1 傳輸層測試契約

- usb.hpp 只接受唯一在場的 0EA0:7301、REV_0100、MI_05 和 WinUSB 服務，依裝置登錄的單一介面 GUID 查路徑。Windows 的 inspect 透過父 Hub 讀取指定連接埠的裝置資訊及設定描述符，不發送電源或設定要求。
- session.hpp 以不共享的 overlapped handle 開啟，前後重查身分與原廠程序。四個 bulk 端點依序為 08、89、0A、8B，封包限制 512 或 1024。只取消自己的未完成要求，等待取消完成才釋放緩衝區。不清除或重置 pipe。Windows 預設心跳與資料階段各有 10 秒期限，資料活動不刷新期限。
- SSH 僅負責 USB 測試控制、輪次識別及摘要，收到 Windows READY 後才啟動 Mac USB。兩端使用獨立實作。Mac 先送 63 bytes 心跳，Windows 核對後回覆。接著往返三個 262144 bytes 框，最後再交換心跳。三框 payload 長度 37、4097、262104，使用每輪隨機非零 32 位元識別、方向標記與合成資料。雙向完整比對框頭、框尾、順序、內容及補零。識別值用於排除舊資料，不作身分認證。
- 僅在第一個 Mac 回覆槽可丟棄首尾全零的無效框或完全符合前輪合成格式的舊首框，最多七次，不重送，不延長期限。其他異常立即失敗。此處置未改動原本 NativeKM 正式傳輸流程。
- 早期實測曾出現首尾為零且內文非全零的無效框與逾時，來源未定。2026-12-26 改用 READY 後最終五輪皆成功，每向 15 框、10 個心跳。這是短時間傳輸層結果，未證明長時間連線或原廠應用層功能。

## W2 原生工作階段

兩端都必須執行本階段的 NativeKM。這裡的登入是應用程式工作階段握手，不是登入 Windows 帳號，也不提供密碼或加密認證。W2 沿用既有 256 KiB Fragment 和 63 bytes 心跳通道，另定雙端專用欄位，不宣稱與原廠程式相容。Mac 的 OperationSlot 只在 NATIVEKM_W2 編譯條件下開放固定控制框建構。

| 指令 | 驗證 |
|---|---|
| `./test-lifecycle.sh` | 只用模擬時鐘與 Swift 模擬傳輸，不連結 USB adapter |
| `python3 -B test_pair.py` | 離線驗證控制程式的成功條件、失敗分類、重試上限與識別碼更換，不連線 |
| `python3 pair.py build` | 沿用 W1 雙端建置、向量驗證，Windows --offline 另執行 W2 成功路徑與 14 個失敗位置 |
| `python3 pair.py session` | 雙向登入、10 次心跳往返、雙向確認登出 |
| `python3 pair.py soak` | 同上，改為 1500 次，約 10 分鐘。若重連，從新工作階段重新計算 |
| `python3 pair.py reconnect` | Windows 收到第 4 個心跳後釋放連線並以 20 退出，Mac 必須逾時，再自動開新工作階段 |
| `python3 pair.py reconnect-mac` | 確認登入後只終止本輪啟動的 Mac 測試子程序，Windows 須出現傳輸逾時，再自動開新工作階段 |

### 登入、心跳及登出

- 每次啟動重新取得兩端介面，確認唯一裝置、介面與 pipe 配置。工作階段使用隨機非零 32 位元 message 值，不是密鑰。SSH 只協調部署、版本、識別碼、啟動和結果。Windows 確認開啟 WinUSB 才送出 READY，真正的握手和心跳只走 USB。
- 四個固定控制階段用各自序號 1–4，index=0、count=1。每一階段由 Mac 先排入讀取及寫入，Windows 完整驗證後回傳對應角色的框。登入請求 01、確認 A1 01、登出請求 02、確認 A1 02。完整比對 262144 bytes，含固定角色、測試名稱、訊息識別、階段、補零、尾標。任一端收到錯誤回覆或長度不合即失敗。只有兩端成功退出才算整輪成功。
- 兩次登入框交換後，Mac 約每 400 ms 發起一次心跳。第 0 位元組為 1，第 1 位元組為方向標記 10/20（十六進位），第 2–5、6–9 位元組為小端工作階段識別與遞增序號，餘下補零。Windows 核對後回覆。序號每輪重頭開始。Mac 只在等第 1 次心跳時可捨棄最多三筆舊式固定樣板或完整符合另一工作階段第 1 筆的回覆，既不計數也不重送、不刷新期限。其他錯誤即停止。
- 每端分開記錄上次有效接收與傳送完成時間，採較早的一個加 10 秒為共同最後期限。資料框不刷新心跳時鐘。maxInMs、maxOutMs 含首次登入到首筆心跳，屬於應用層觀察值。登出在設定次數完成後進行，沒有涉及 USB 重置、登出系統帳號或停止服務。

### 復原範圍

Mac 的 pair.py 管理兩端程序，僅在受控中斷符合預期，或登入後 Windows 回報傳輸逾時且 Mac 也逾時或被終止時，等待 1 秒、2 秒，最多重連兩次。每次更換工作階段識別並重查原廠程序和 USB 身分。逾時不代表登出成功。只有重連後完整經過登入、心跳與登出才算復原。SSH 斷線、錯裝置、格式錯誤、異常權限和實體拔除不自動處理。測試期間應保留獨立鍵鼠。

W2 為有界工作階段，獨立 W2 測試不包含 W3 鍵鼠切換或常駐剪貼簿。遇到首次心跳殘留，須區分前一工作階段、未驗證資料及真正逾時。不要為了使測試通過放寬控制框驗證。

### 2026-12-26 實測紀錄

W2 當時使用 Windows 建置 049D6AC0D3CCC6317FAC78717614CE74A9260F61EC7DCD8B2197ACBDBC6CE69B。早期兩輪在第一筆心跳失敗，其中一次辨識到角色與序號相符但工作階段不同。首次加入有限捨棄後有一次排除舊心跳並成功完成。下列長測沒有捨棄紀錄。長測期間另增控制程式的 Mac 退出測試及結果檢查，兩端二進位未變。最終版控制程式另跑兩方向中斷、短週期及 W1 回歸。

| 本機摘要 | 結果 |
|---|---|
| .build/w2-soak.log | 14:00:15 至 14:10:16，1500 次往返、零重連。Mac 600145 ms，收/送最大間隔 641/636 ms。Windows 600157 ms，收/送最大間隔 703/719 ms。雙向登出確認 |
| .build/w2-reconnect-mac.log | 停止本輪 Mac 測試程序，Windows 等候逾時 258，第一次重連完成 10 次往返及雙向登出 |
| .build/w2-reconnect.log | Windows 故意不回第 4 筆，Mac 等候逾時，第一次重連完成 10 次往返及雙向登出 |
| .build/w2-session.log | 短週期 10 次往返，零重連，雙向登出 |
| .build/w2-regress.log | W1 五輪，雙向各 15 個完整資料框、各 10 個心跳 |

實測未拔線或重置，因此不能推斷能修復裝置消失、橋接晶片卡死或實體供電問題。

## W3 Mac 鍵鼠切換至 Windows

此階段依使用者接法，鍵鼠留在 Mac，F1 切至 darkroom-win，再按 F1 返回。Windows 原生程式使用 WinUSB 交換控制權狀態，實際輸入經 SmartKMLink 的 USB HID 介面送到 Windows 實體主控台。SSH 控制程式不接收按鍵或滑鼠資料。不能把實體 USB 輸入導向 RDP 工作階段。沒有安裝驅動、背景監聽鍵盤、記錄輸入、切換螢幕或變更 USB 供電的功能。

| 指令 | 用途 |
|---|---|
| `python3 pair.py console` | Windows 查詢實體主控台工作階段是否作用中並已解鎖 |
| `python3 pair.py switch-test` | 真 USB 交換，模擬允許兩次切出和返回，不建立 HID 傳送器 |
| `python3 pair.py switch-guard` | 真 USB 交換，由 Windows 實際工作階段決定是否允許，仍不傳送 HID |
| `.build/peer --panel-check` | Mac 顯示 3 秒測試窗，核對介面及 F1 註冊，不傳送 HID |
| `python3 pair.py switch` | 最長約 180 秒的人工驗收，Windows 主控台不就緒時直接拒絕，不能自動重連或重播輸入 |

Mac 用 Carbon 註冊單一 F1 熱鍵。控制窗只在取得焦點且收到本輪有效回覆後轉送輸入。以功能鍵模式按 F1（部分鍵盤需 Fn + F1），等顯示正在控制 Windows，再移動滑鼠、按鍵。以 F1 或 Esc 回本機，關閉控制窗可提早結束。若未取得全域熱鍵，需在控制窗內按 F1。實體測試只用空白記事本和無敏感性測試字元，不輸入帳密。SSH 工作階段本身不是互動桌面。

控制狀態附在 W2 心跳的第 10、11 位元組（從零開始），0x53 為模擬、0x4B 為實際主控台檢查。狀態 0 本機、1 請求或授權、2 結束、3 拒絕。比對整個心跳含方向、序號、工作階段及模式。參考 Microsoft WTSGetActiveConsoleSessionId 和 WTSInfoExLevel1 的 SessionState、SessionFlags。本機桌面狀態採樣非連續，無法保證下一刻的前景視窗或安全桌面狀態。

Mac 只認同一橋接器的介面 3、4、5，使用相對位移、三鍵、垂直滾輪、常用 ANSI 實體鍵位及修飾鍵。鍵盤對應採 Windows 當前輸入配置。F1 和 Esc 留在 Mac，macOS 保留組合鍵及特殊媒體鍵不保證能轉送。失焦、拒絕、測試結束或授權超過 1.5 秒未刷新時，在事件迴圈返回本機並嘗試送出全放開報告；硬體斷線或程序遭強制結束時不保證遠端收到放開事件。控制權狀態確認不能替代實際移動及輸入驗收。

### 2026-12-26 Mac 操作習慣實機驗收

Mac 本機操作沿用原系統設定。F1 取得 Windows 控制權後，CapsGesture.swift 只在前景控制期間以 HID usage page 7、usage 0x39 辨識 Caps Lock 按下與放開。需要已存在的輸入監控權限，工具不申請或變更權限。失焦、切回、本輪結束或逾時會解除偵測，清除未完成手勢。只顯示統計，不記錄輸入內容。

- 短按少於 500 ms，轉送一組 Shift 按下與放開，依賴 Windows 注音已設定單按 Shift 切換中英。
- 長按 500 ms 至 10 秒，放開時轉送一組 Caps Lock 按下與放開。兩種手勢的按下與放開相隔 60 ms。單按實體 Shift 不轉送，搭配字母、滑鼠點擊或滾輪則保留修飾功能。
- 不在 F1 切換時猜測或強制同步鎖定狀態。Windows 的 `python3 pair.py caps` 只讀橋接器指示燈。Windows 本機大小寫改變前後均曾讀到 0，不能用它推定輸入法或桌面鎖定狀態。
- 本機 `.build/peer --caps-preview` 只做前景辨識，不轉送。實測兩次按下及放開，短、長各一次。第一版 Windows 兩種手勢都沒反應；加入按鍵間隔和忽略重複修飾狀態後，實機辨識 4 次短按、1 次長按，五組報告完成，雙端各一次切出和返回、零拒絕、正常登出。使用者確認短按切中英、長按切大小寫、單按 Shift 不切中英都成功。兩項修正一起測試，未單獨歸因。

## W4 原生雙向文字及圖片剪貼簿

Windows 端的 SSH 程序在 Session 0。這個工作階段的剪貼簿與使用者桌面分開。一般同步只有在 Windows 實體主控台已登入且解鎖，並由使用者在該桌面明確啟動本輪程式時，才可以讀取使用者新複製的內容。控制窗在 Mac 端，起始暫停。按開始或恢復會重新採用當時的剪貼簿版本為基準，不傳舊內容。兩端的剪貼簿不會自動備份或復原。請在開始前自行保存重要內容。限時 10 分鐘，關閉 Mac 控制窗會請求雙向登出。這個入口不會啟用 F1 或接管鍵鼠。

| 指令 | 用途 |
|---|---|
| `python3 -B pair.py build` | 重建兩端、跑離線資料格式驗證及 W1 合成向量 |
| `python3 -B pair.py board-test` | 限空白的 Windows 非互動工作階段，使用 Win32 API 寫入及回讀合成文字、DIB |
| `python3 -B pair.py clip-test` | Mac 專用 NSPasteboard 與 Windows Session 0 的剪貼簿透過實際 USB 自動雙向傳送。只接受本輪自己寫入的合成內容，不讀桌面剪貼簿 |
| `python3 -B pair.py prepare-clipboard` | 只準備入口。在實體桌面開啟 %USERPROFILE%\NativeKM-W1，雙擊本輪提示的 W4 啟動檔，見 Waiting for Mac 後保持視窗開啟。由雙擊起等候約 10 分鐘，不常駐 |
| `python3 -B pair.py clipboard` | 確認本輪 ready 後才允許 Windows 程式開啟 WinUSB。核對程序路徑、工作階段、執行檔雜湊和本輪識別碼。Mac 顯示控制窗後按開始。未啟動或逾時不自動重試 |

### 讀寫與隱私界線

- W4 用既有 WinUSB 與 IOKit 介面、裝置及原廠程序檢查，保留獨立 10 秒期限。登入、登出沿用 W2。63 bytes 心跳帶傳輸狀態、資料類型、總長度、起始輪次、分片索引、完整內容 SHA-256 和前一筆確認。只有 USB 承載內容及摘要。摘要不寫入日誌或透過 SSH 回傳。Windows 啟動檔只保存執行參數，結束檔只寫退出碼。自動桌面測試失敗時僅保存固定錯誤標籤和 Win32 代碼。SSH 部署與 SCP 互通性向量不含使用者內容。
- 每個心跳最多一片，固定 256 KiB、首尾標頭一致，核對方向、工作階段、輪次、大小、順序與零填充。第一輪只允許有限捨棄格式完整且屬於其他工作階段的通知，不刷新期限。完整內容驗證通過後才交給接收端。同步衝突捨棄，兩端各自保留本機內容。寫回後記住本機版本與記憶體內摘要避免回送。停用時清除待傳及待收狀態。
- 不提供路徑、附檔、XML 或命令執行協定。只傳有效 UTF-8 純文字、無 NUL、最多 65000 個 UTF-16 單位並沿用 Mac PlainText.command 的長度檢查。圖片採用經白底合成的 24-bit DIB，Mac 支援 PNG/TIFF，Windows 支援可取得相容 24/32-bit BI_RGB DIB 的圖片。圖像單邊不超過 8192，最多 16777216 像素，原始物件與傳輸物件各限 8 MiB。透明度、原始檔案格式與中繼資料不保留。
- Mac 沿用 PlainTextPolicy、MacScreenshot、Raster、Bitmap，使用 currentHostOnly。Windows 的輸出附加排除歷史及雲端同步標記。跳過可識別的檔案、機密、混合或不支援的格式。第三方程式是否標示機密無法保證，請勿在同步期間複製密碼。接收端只在版本相符時嘗試取代剪貼簿，無法保證平台在清除後寫入失敗時能恢復舊內容。

### 2026-12-26 隔離測試

Windows 使用者桌面的程式與 Session 0 不共用剪貼簿。離線重現 CloseClipboard 後版本改變，改在關閉後比對 owner 與版本。初次中止後還觀察到連線留下的舊工作階段心跳。新版於首輪最多捨棄三筆可驗證的舊 W4 通知。另在 Windows 首次登入前，最多捨棄三個首尾全零或屬於其他工作階段的舊資料框。上述丟棄不延期、不解析內容或回覆，仍須完整匹配本次登入。錯誤格式或逾時停止。

雙端合成測試含中文、CRLF、非 BMP Unicode 字元及 513 × 257 的多框圖片。Windows 以 OpenClipboard、CF_UNICODETEXT、CF_DIB 回讀，Mac 以獨立 NSPasteboard 回讀並比對標準化像素。每輪兩向各一筆文字及一張圖片，另在同時複製、Mac 圖片途中 Windows 複製、Windows 圖片途中 Mac 複製三種情況丟棄衝突傳輸。初版連續三輪每端 sent=2 applied=2 conflicts=3 skipped=0，均正常登出。W1 五輪、W2 短連線與 W3 不傳送 HID 的主控台切換檢查通過。此結果不代替使用者桌面應用程式的實際複製與貼上。

### W4 實體桌面自動測試

先依 darkroom-win 技能核對時段、主機隔離和桌面狀態。限使用者已明確授權的 W4 暫時互動排程及覆蓋雙端剪貼簿測試，開窗前先通知。從本目錄執行 `python3 -B -u desktop_test.py --replace-with-synthetic`。這個入口不需要額外遠端桌面、網路服務或手動複製。Mac 測試期間使用一般剪貼簿，Windows 透過 darkroom-ps 建立只供本輪呼叫的一般使用者互動工作。它限已登入的 DarkRoom、沒有自動觸發器、執行期限 4 分鐘，只啟動通過雜湊檢查的 NativeKM --clip-desktop-test。結束時依唯一名稱、程式和引數核對後取消註冊，另查是否殘留。若遠端連線中斷或控制程序被強制終止，須先查詢該次輸出的確切工作名稱，不能假設已移除。

這個入口會取代原有剪貼簿，無備份、無還原。開始時只記錄版本，測試資料只用內建合成樣本。Windows 核對擁有者，兩端核對版本及固定測例，遇到外部複製即停止。兩端結束前僅清除仍能確認為自己寫入的測試版本。工作階段與傳輸均使用 USB，識別碼與測試控制透過既有 SSH。不要用此入口測真實文件。

Windows 合成來源使用 513 × 257、由上而下的 32-bit BI_RGB DIB，轉成標準 24-bit 傳輸。Mac 回讀重新編碼後的像素，再以 NSImage 檢查剪貼簿圖片可載入及尺寸。這是 Windows 截圖格式的自動驗證，不操作剪取工具，也沒有擷取使用者畫面。第 340 次脈衝再送一次 Windows 圖片，驗證衝突與長時間閒置後仍可用。

### W4 2026-12-26 驗收

使用者手動驗收兩方向文字與 Mac 截圖貼至 Windows 小畫家。其後一次逾時，當時 Windows 僅有退出碼 1，未能確定原因。Windows → Mac 由後續自動驗收涵蓋，未手動執行 Windows 剪取工具。

初次互動排程測試中止，之後加入 Windows 固定錯誤標籤和狀態碼診斷。15:30:14 至 15:32:29 的 330 輪實體桌面測試正常完成。最終版 Windows 建置 797D11278F8176D5AF52E8ED6D53BFD828E62A598FD33CB473DA8B4E6B524849，15:33:35 至 15:35:57 第 346 輪正常結束。Mac 確認送出 2 筆、套用 3 筆（包含兩次 Windows 32-bit 合成來源圖片）、3 個預期衝突及 0 略過，兩端退出碼皆 0。15:36:09 再查無 NativeKM-W4-* 工作或 NativeKM.exe 執行中。未記錄剪貼簿資料。長時間常駐及 W3、W4 同時運作未驗證。

## W5 雙端原生單檔傳輸

在本目錄執行 `python3 -B pair.py build`。Windows 端只使用 darkroom-win 既有 MI_05 WinUSB。SSH 負責部署、確認版本、協調工作階段和取得結果。W1 的 SCP 向量只供離線互通檢查。W5 的檔名、資料、SHA-256 和確認都經 USB，兩端各自產生來源或寫入私有目錄。

| 自動測試 | 每方向的合成檔 |
|---|---|
| `python3 -B pair.py file-resync` | 獨立 USB 合成標記，首輪探測後必須再通過三次完整往返，不開啟檔案 |
| `python3 -B pair.py file-test` | 8,388,625 bytes |
| `python3 -B pair.py file-large` | 67,108,881 bytes |
| `python3 -B pair.py file-stress` | 546,485,183 bytes |
| `python3 -B pair.py file-recover` | 送出第 8 框後交換心跳，傳送端釋放介面，不送完成框。接收端須在等第 9 框時逾時。兩端清除測試目錄後，以新識別碼重新傳完整合成檔 |

- 各次連線只允許一個方向、一個非空的一般檔案。沿用 Finder 檔名規則，ASCII 字母、數字、空格及 `._-()+`，1 至 200 bytes，拒絕保留名稱、首尾空格或點、路徑和替代資料流。無副檔名白名單。大小限於檔案系統可用空間和 32 位元框序號可表示範圍。
- 雙端先以 63 bytes 心跳確認角色、識別碼、序號、W5 和方向，再交換 W2 登入。首筆心跳僅能略過完整符合舊工作階段的心跳，首筆登入僅能略過不同識別碼的有效外框或頭尾全零的無效框，各限三筆，不刷新期限。Mac → Windows 每個內容框都要等 WinUSB 提交該框非同步讀取要求，並回傳含本輪識別和序號的 0xD6 就緒訊號後才送。0xD6 不刷新期限。兩向每 8 框和階段交界交換心跳，10 秒期限只由雙向心跳更新。資料框沿用 W1 的 256 KiB 外框。Mac 在每個內容框末端加 32 bytes SHA-256，一次寫入 262176 bytes，讓末包有可辨識的長度。序號及方向檢查與每次 USB 操作的程序檢查都保留。兩端需一起更新。序號 5 為檔名、長度雙欄，分別使用 ASCII 與 UTF-16LE、小端與大端 64 位元整數。序號 6 起為內容。完成及確認各帶完整雙欄及 32 bytes SHA-256。無金鑰身分認證或加密，僅供可信任的直連對端。
- 接收每框寫入後從同一檔案讀回計算摘要，可能命中作業系統快取。核對摘要後刷新檔案、禁止覆寫地改名並檢查實際目錄項、大小與身分。最後確認並正常登出。合成測速採 Mac 單調時鐘，從第一框前到完成證明交換結束，包含分段心跳、讀寫與雜湊，不含建置、來源產生、登入及登出。真實模式不輸出檔名、路徑、內容或摘要。
- 復原測試驗證軟體中斷後可重新開啟並傳一個新合成檔。沒有斷點續傳、強制拔線或重置。接收程序被強制結束時，私有目錄可能殘留。不得因逾時自動重傳使用者資料。

### 短讀和對齊

- 每個 W5 Mac → Windows 內容框由 Windows 先掛入讀取，回傳 0xD6，綁定工作階段、方向、序號及第幾次嘗試。讀取緩衝區對齊至 263168 bytes。允許同一框內最多八次非零讀取，只有 512 倍數的中間分段能繼續收集。出現 32 bytes 尾包時，須剛好收齊 262176 bytes、通過框摘要及原有完整外框檢查，才寫入暫存並讀回。下一框的就緒訊號同時確認上一框。每組第八框及最末框另回 0xD7。
- 收到 32 bytes 尾包而總長不足時，確認兩個框頭都對應當輪與該框才要求重送。遇到 511 bytes 尾包時只允許檢查當前框頭，丟棄資料後以 0xD8 要求當輪合成標記。須完整符合，或嚴格通過偏移、前後段核對，才可要求重送。每框含首次最多四次，Mac 重用同一份不可變資料。就緒、確認、要求重送與重新對齊都不延長原有心跳期限。超時、摘要不合或意外回覆立即停止。短框永不寫檔。其他模式與 W5 控制訊息仍嚴格要求單次完整長度。
- `file-resync` 只在獨立合成測試中使用。首輪最多略過七個不符的整框。若 Windows 讀到偏移的當輪探測標記，只有偏移為 512 倍數、不超過半框且後面每一位元組都符合合成樣板，才要求剩餘長度並比對樣板尾部。該探測不用作傳檔或登入，後面三輪不得略過任何不符框。無法對齊即停止，不重置或清除 USB pipe。

### 桌面單次傳送

用 `python3 -B desktop_file.py win` 傳到 Windows，或 `python3 -B desktop_file.py mac` 傳到 Mac。在 Windows 實體桌面執行當次顯示的 W5 啟動檔。傳送端等候提示後在 Finder 或檔案總管複製一個本機檔案，確認傳送。接收端須先同意接收一個檔案並取代剪貼簿。確認及快照在 USB 登入前進行。兩端顯示成功後才在接收端空白資料夾貼上。成功的私有副本會保留供貼上，不自動開啟或解壓縮。此模式與 W3、W4 分開使用。pair.py 的合成傳輸不操作桌面。

Windows 端另核對前景檔案總管選取的唯一檔案和 CF_HDROP。Ctrl+C 的複製旗標可為 1，只有 Explorer 持有剪貼簿時也允許 5，絕不執行連結或移動。拒絕單獨出現的串流、ANSI 描述符或不相符的來源。只有剪貼簿擁有者是 Explorer 且通過本機路徑、單檔選取、複製效果、使用者確認和原有保密檢查時，才能忽略額外附帶的一組 Unicode 描述符與串流。程式不讀取那些串流。

`python3 -B desktop_accept.py --replace-with-synthetic win` 或 `mac` 是獨立桌面驗收，參數是目的端。需取得當次暫時互動排程和取代剪貼簿的同意。使用 FinderProbe.swift、ExplorerProbe.cs 對當輪合成檔操作，按目的地重新核對檔名、大小與 SHA-256。測後查驗排程移除。


### 2026-12-26 舊版 32 KiB 分寫測試

- Mac 和 darkroom-win 經 Hagibis USB，最終建置紀錄在 `.build/w5-split-build.log`。先前有短讀、逾時及 2048 bytes 偏移，`.build/w5-seg-file-resync.log` 及 `.build/w5-split-file-resync.log` 記錄對齊後成功。最終版仍有一次正向第 24 框未完成（`.build/w5-split-file-large.log`），另跑診斷後再測雙向 67,108,881 bytes 成功（`.build/w5-split-second.log`）。無法由此證明間歇問題已排除。
- `.build/w5-split-stress.log` 每向 546,485,183 bytes，2085 框，Mac → Windows 68.989 秒、7.55 MiB/s，Windows → Mac 43.437 秒、12.00 MiB/s。兩向檔名、大小、SHA-256 與正常登出均通過。此為單次結果。舊版短讀 197120 + 65024 的收集邏輯使用離線合成資料驗證，這次大檔未觸發 Windows 分段收取。
- `.build/w5-split-file-recover.log` 兩向各中斷一次，清除暫存後以新工作階段傳送 8,388,625 bytes 通過。`.build/w5-split-{regress,session,clip-test}.log` 記錄 W1 五輪、W2 十次心跳及 W4 隔離圖文回歸。11 項 Python 測試含桌面協調替身。桌面實際操作尚未驗收。

### 2026-12-26 桌面驗收與短讀定位

- 原先 32 KiB 分寫重測在 Mac 171 框、Windows 170 框停住（.build/w5-base2.log）。Windows 尚在等第 171 框，Mac 已開始等待下一個就緒訊號，資料沒有推進，獨立心跳期限到期。單靠 Mac 寫入完成無法判定對端已收齊。
- 加上 32 bytes 摘要後，曾只收到 246304 / 262176 bytes（.build/w5-seal-file-large.log）。另一次 60927 bytes，除以 512 餘 511（.build/w5-digest-file-stress.log），其後合成探測看到 2048 偏移（.build/w5-511-check.log）。不能據此判定是哪顆晶片、Hub 或驅動造成。
- .build/w5-marker-file-large.log 中兩次各少 512 bytes，但首尾欄位吻合；兩次都僅重送該框，最後驗證成功。該版 .build/w5-marker-file-stress.log 正向 546485183 bytes，重送一框，54.775 秒、9.51 MiB/s，雙向成功。
- 桌面驗收先重現 Windows 一般 Ctrl+C 附帶 Unicode 描述符與串流且 Preferred DropEffect=5。僅限核對 Explorer 來源後接受複製和連結並列，程式不建立連結，拒絕剪下。Mac 曾在接收程式退出後看不到檔案項目，改為 currentHostOnly 寫入明確的 fileURL 與回送防護標記，寫完再核對。未修改預設檔案管理程式。
- .build/desktop-mac-163917.log 與 .build/desktop-win-163935.log 同一建置兩向通過。測試用 1048593 bytes 的合成檔，Finder 用 ⌘C、⌘V，檔案總管用 Ctrl+C、Ctrl+V。兩端獨立核對目的資料夾項目、實際長度及 SHA-256，兩次排程均移除。先前一次 Finder 選取失敗後清理了同輪殘留的 Windows NativeKM，測試框架已補對應清理。成功貼上副本與測試目錄可能留在本機暫存或 Windows 測試工作目錄。

- 最終建置 .build/w5-local-build.log。正向同大小 546485183 bytes 連續三次各 2085 框，52.769 / 64.676 / 58.458 秒，9.88 / 8.06 / 8.92 MiB/s，分別重送 0 / 2 / 2 框。每次重送均為少 512 bytes、頭尾相符，單次重送後通過。反向 38.721 秒、13.46 MiB/s。見 .build/w5-accepted-file-stress.log 和 .build/w5-accepted-forward.log。三輪未遇 511 尾包，0xD8 線上恢復仍待實測，不能保證長期無故障。
- .build/w5-accepted-{file-recover,session,clip-test,regress}.log 涵蓋雙端軟體中止、清理與新連線，W2、W4 和五輪 W1。2026-12-26 16:45:13 核對兩端測試程序已退出，Windows W5 排程 0，IPv4 預設路由 0，三設定檔 outbound Block，DenyDeviceClasses=1，執行原則 Restricted。

## W6 雙端常駐

- Windows 雙擊 NativeKM.exe 或執行 `NativeKM.exe --resident`。一般桌面程序以系統匣顯示目前狀態。Windows 主控台需已登入並解鎖，WinUSB MI_05 必須允許該帳號存取。無須用 SSH 協調正式連線。
- Mac 執行 `.build/peer --resident`。F1 切到 Windows，F1 或 Esc 返回，沿用 W3 前景、鍵鼠放開、Caps Lock 及 1.5 秒租期。圖文起始暫停，按開始同步後只處理新內容。兩個控制窗任一關閉都會結束 Mac 常駐，Windows 可從系統匣選擇結束。
- 從 Mac 控制窗按送檔或收檔。先結束圖文工作階段，再確認單檔。傳到 Windows 時在 Finder 新複製並確認，再於 Windows 同意。傳到 Mac 時先在 Mac 同意，再從 Windows 檔案總管複製並確認。Windows 確認期仍可按 F1。進入檔案資料階段前歸還鍵鼠，傳完重新建立暫停的圖文連線，再到目的端空白資料夾貼上。傳檔期間不並行轉送鍵鼠或其他剪貼簿內容。失敗不得自動重送先前的整個檔案。
- USB 占用或失聯時先釋放介面與鍵鼠，再重新列舉、檢查原廠程序、裝置、端點和實體桌面。Mac 最長每 4 秒重試，Windows 每秒重試，另計 USB 等候時間。沒有驅動安裝、硬體重置、清空 pipe 或斷電。原廠仍在時須先結束原廠傳輸。Mac 等待窗及 Windows 系統匣可由使用者要求原廠正常退出，僅針對已知應用程式位置。若原廠只在背景、程序權限不符或自動重開，會繼續等待，需使用原廠自己的退出功能。
- W6 的 63 bytes 握手用非零隨機工作階段識別與對端隨機值往返，檢查角色及模式。限定三個可辨識的過期回覆，不重設期限。這屬於舊資料排除，沒有提供加密或裝置認證。只連接受信任的主機。W4 通知尾兩個保留位元組在 W6 才承載控制權與模式。每次連線重新取得使用者同意的範圍，圖文連線不沿用過期剪貼簿。兩個檔案方向使用獨立 W5 流程。
- 登入自啟預設不套用。只有使用者另行批准後才可執行各端 `--enable-login` 或 `--disable-login`。Windows 用該使用者 Startup 資料夾中的 NativeKM.lnk，不寫 Run 登錄檔。登入自啟使用 `--login-resident`，需從系統匣允許當次連線。Mac 產生個人 LaunchAgents/local.nativekm.resident.plist，下次登入執行。兩端都要先選好穩定的程式位置，不要把測試建置路徑設為登入項。隔離測試只寫專用暫存資料夾。

### W6 驗收與限制（2026-12-26）

- 在本目錄執行 `python3 -B pair.py build` 後，`python3 -B pair.py resident-test` 只使用隔離剪貼簿。程式於第五次通知後釋放 Mac USB 介面，Windows 要求精確逾時，兩端重新開啟並更換識別碼。此故障注入使用受控等待，未拔插硬體。其後執行圖文、兩次單檔及圖文四個階段。診斷記錄為 .build/w6-build-171526.log 和 .build/w6-resident-test-171735.log。前版曾卡在過期回覆，最終版實際略過一個已核對的舊回覆後成功。
- 下列桌面測試需要獨立取得該階段的使用者暫時互動排程授權及桌面操作同意。測試執行時不可同時使用其他 USB 入口。合成資料會取代剪貼簿。排程限定 Interactive 及 Limited，用完移除。合成檔及貼上副本可能保留在暫存和測試目錄。
- `python3 -B desktop_test.py --resident --replace-with-synthetic` 在 Windows 實體工作階段和 Mac 一般剪貼簿執行。W6 的 physicalTest 選擇實體剪貼簿，沿用 W4 精簡測例，舊紀錄字樣 mode=isolated 只反映 W4 的測例選擇。曾發生對端未及啟動與第 33 框後逾時。將排程就緒等待移至 USB 計時前，未放寬 10 秒期限。最終 .build/w6-desktop-173821.log 兩端結束碼皆 0，完成兩輪雙向圖文與中間兩個方向 8388625 bytes 合成檔，未證實每次等待的根因。
- `python3 -B desktop_accept.py --resident --replace-with-synthetic mac` 及 `win` 使用正式常駐入口，依目的端驗證 Finder 和檔案總管。記錄 .build/w6-desktop-172311.log、.build/w6-desktop-173118.log。雙向各 1048593 bytes，含檔名、大小、目的檔 SHA-256、返回暫停同步和正常退出。
- `python3 -B desktop_accept.py --resident --physical-f1` 就緒後須由本人操作 F1。合成按鍵未取得控制，實體 F1 切出及返回通過，.build/w6-desktop-173358.log。此入口不記錄輸入內容。
- `python3 -B package_resident.py` 收集已驗證的兩端建置到專案根目錄下的 `Builds/NativeKM-W6-<版本>/`，版本沿用 Windows 執行檔 SHA-256 前十碼，已有同版目錄時不覆寫。完成 Mac、Windows、Both 三個 ZIP 和 SHA256SUMS 後才更新 `Builds/Latest`。編譯中間檔與測試紀錄仍留在 .build。Mac 目錄內需保留 NativeKM 和 NativeKM.command 兩個檔案。此為測試包，未安裝或啟用登入項。17:39:21 Windows W6 任務 0，NativeKM、ExplorerProbe 與查核的原廠程序 0，原廠 CS Dispatch 仍存在。防火牆三設定檔均啟用且 outbound Block，IPv4 預設路由 0，DenyDeviceClasses=1，執行原則 Restricted。此為 17:39 前的驗收狀態。拔插及原廠程序後續結果見下節，未測重登或公司管控主機。

### 2026-12-26 W6 重連與 F1

- 舊版實際拔插一次，17:47:42、17:48:12 先後兩次消失，後者連上游兩條 Hub 的登錄識別也改變。未查明硬體原因。其後多次 W6 negotiated 和 W3 ready 後沒有 W4 connected。舊版會在等登入控制框期間啟用熱鍵，還不能送控制權請求。grants=0 是 Mac 本機計數，不代表 Windows 明確拒絕。原廠是在首次失敗之後才啟動。Mac 曾觀察到原廠釋放和 W6 接手，未證實退出按鈕因果。Windows 原廠啟動遇到 UAC，後由本人從系統匣退出，未更改原廠啟動項。
- 新版兩端必須一起換。協商後先在同一 USB 介面以合成標記對齊，再確認三次完整往返。W6 會驗證並有限度捨棄不同工作階段的完整舊通知。登入兩個控制框及第一輪本機暫停心跳都通過後才啟用 F1。重連不沿用舊控制權。保留每框身分、前景、Windows 實體桌面與獨立 10 秒期限。診斷分階段記錄控制權請求、授權及中斷，無輸入內容。
- ReconnectTests.swift 模擬第一筆登入回覆停滯。舊版 10 秒期間提前處理鍵鼠事件 40 次，新版 0，逾時取消仍生效。.build/w6-recovery-build-180256.log 和 .build/w6-recovery-180538.log 包含離線驗證及隔離 USB 回歸，實際略過一個已完整驗證的前輪回覆。這不能推定所有舊登入失敗都由殘留引起。
- 以下桌面測試需當輪同意暫時互動排程，剪貼簿暫停。`python3 -B desktop_accept.py --resident --reconnect-f1` 只讓測試自行啟動的 Windows 端正常退出後再啟動，.build/w6-reconnect-desktop-180618.log 兩端序號 163 授權，返回 Mac 成功。
- `python3 -B desktop_accept.py --resident --hotplug-f1` 須先確認接線、可寫入裝置和實體操作授權。人工拔插與 F1 分開通知。.build/w6-reconnect-desktop-180843.log 在 121 次通知後觀察 Mac USB 移除、Windows 完成要求回報 31，原位重新列舉且 Mac PID 98618 不變。重新登入、連續 35 秒未再斷開後，兩端序號 339 授權，使用者回報成功且記錄顯示返回 Mac。退出時 438 輪結束，後續 hello 零次通知逾時屬於等待下一連線。測試排程移除，18:10:58 核對原廠與測試程序均未在執行，網路隔離維持。單次熱插拔成功未涵蓋上游 Hub 再次意外消失的狀況。
