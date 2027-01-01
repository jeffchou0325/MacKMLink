# MacKMLink 交接｜2026-12-18 14:21 台北時間

## 發布入口

日常使用 [Builds/Mac/NativeKM.app](Builds/Mac/NativeKM.app/) 及 [Builds/Windows/NativeKM.exe](Builds/Windows/NativeKM.exe)。版號見 [VERSION.txt](Builds/VERSION.txt)，原始套件見 [Archive](Builds/Archive/)。以下 Latest 和雜湊目錄均為當時部署紀錄。

## 9.2.0 部署（2027-01-01）

- Mac 與 darkroom-win 皆從固定入口執行 9.2.0，Windows SHA-256 前綴 2A1A9BEA48。已核對 USB、資料通道、固定簽章、Dock、捷徑、登入與右鍵設定。兩個暫時排程和輔助程式已清理。[正式套件](Builds/Archive/9.2.0/)及 [9.1.1 備份](Builds/Archive/9.1.1/)均通過校驗。
- 換版前測試版完成 Finder 右鍵多選與 Windows → Mac Finder 資料夾貼上，合成檔案與目錄雙向一致。正式版完成雙端離線回歸與重開連線核對，未重做實機傳檔。Mac 選單可檢查權限。詳見 [使用說明](Builds/README.md)。

## 9.1.1 部署（2027-01-01）

- Mac 與 darkroom-win 固定入口均為 9.1.1，已核對執行中程序與資料通道、固定簽章、Dock、Windows 桌面捷徑、雙端登入與右鍵設定。兩項一般使用者暫時排程已移除。[正式套件](Builds/Archive/9.1.1/)及 [9.1.0 備份](Builds/Archive/9.1.0/)已核對。
- 測試版透過 Windows Shell 授權後寫入 D 槽根目錄成功。版本資源更新後執行雙端離線與合成框測試。公司環境的鎖定與解鎖仍需另驗。
- 9.1.1 的檔案傳輸限單一檔案。

## 9.1.0 驗收（2026-12-30）

- Mac 和 darkroom-win 已部署 9.1.0，Windows 執行檔 SHA-256 前綴 9CD27E4F9A。已核對固定簽章、啟動設定、捷徑、右鍵命令和資料通道，保留 9.0.1 備份。
- 使用者確認鎖定後可用 Mac 鍵鼠手動解鎖 Windows，解鎖後重新連線。測試使用 Mac 命令列常駐核心。公司環境尚待驗證。
- 較早的 9.1.0 測試版以合成錯誤 0xE00002ED 驗證 F1、背景重試與恢復後的雙向圖文及正向單檔，不代表實際硬體故障已重現。每輪核對雙端執行檔、程序及 Windows 工作階段，避免重新登入後混用版本。

## 9.0.1 驗收（2026-12-29）

- Mac 和 darkroom-win 已部署 9.0.1。Windows 執行檔 SHA-256 前綴 A3C5F16B4B，完整值見 [9.0.1 校驗清單](Builds/Archive/9.0.1/SHA256SUMS)。免配對、無傳輸加密，限可信任的直連對端。
- 換版前以中文檔名測試版 17DC7D2690 驗收雙向 USB 鍵盤貼上。Mac 傳出 16,777,233 bytes，Windows 傳出 1,048,593 bytes，檔名、大小及 SHA-256 均相符。正式版由使用者確認中文檔名專用右鍵貼上成功。
- 兩端登入項已核對，未登出測試。darkroom-win 備份並停用個人 CS Dispatch。Windows 和 Mac 分別拔插一次後自動重連，監測未見原廠程序，使用者確認兩輪 F1 及鍵鼠正常。公司環境仍待驗收。

## 歷史研發測試環境（2026-12-27）

- 2026-12-27T23:02:33+0800 僅 Mac 已正式部署 7.0.11（NativeKM-W7-9380806A74-051D489474），以 NativeKM Local Code Signing 固定簽章，7.0.10 備份保留，Dock 驗證成功，Windows 未更新。正式 App --input-check 回報 granted，正常重開後程序 58387 已連線且 ListenEvent authValue=2。2026-12-27T23:05:44+0800 本人實測確認「都成功了，Caps Lock 短按切換中英文、長按切換大小寫都正常，單按 Shift 也不會切換輸入法。」記錄 NativeKM/Windows/WinUSB/.build/release711。

- 22:04:50 正式部署 7.0.10，Builds/Latest → NativeKM-W7-9380806A74，Mac 核心 A5CCDED414，Windows 9380806A74（保留實測 EXE，未內嵌版本號，核對完整 SHA-256）。Mac 服務 1 筆，Windows 系統匣已確認連線、允許瀏覽及傳入已勾選，顯示註冊右鍵選單操作。未替本人註冊 Windows 選單。7.0.9 備份、Dock、捷徑及隔離已核對，臨時排程和輔助程式 0，授權用畢。NativeKM/Windows/WinUSB/.build/release710/ 的 pack.log、deployment.log、final.log 為依據。實測版來源對照為 .build/finder-fix/candidate，原 .build/pair 的 Mac 來源已過時。以下為舊版歷史。

- 12:33:32 本人選「Ａ」，已將 7.0.8（5688DEED99）部署至 Mac 與 darkroom-win。核對簽章、SHA256SUMS、Dock、Windows 捷徑、7.0.7 備份、程序與 KM 正在控制 Mac。臨時排程 0，隔離維持，換版授權已用畢。Finder 右鍵「服務 → 傳送到 Windows…」須先由 Windows 系統匣允許本次連線，斷線後需重新勾選。換版前同核心實機驗收 16777233 bytes 合成檔 SHA-256 相符，同名拒收、撤權拒絕瀏覽。正式部署後未再傳檔。

- 00:50:27 經本人「允許，部署兩端並恢復連線」，7.0.7（5FCA96C5F9）正式部署至 Mac 和 darkroom-win。已核對四包 SHA-256、Mac 簽章、Dock、Windows 桌面捷徑、執行檔及 7.0.6 備份。KM 正在控制 Mac，Windows 安裝位置程序 1，臨時排程 0，兩筆舊暫存仍在，Explorer PID 3712 未換，網路隔離維持。未重傳原檔，實際使用者檔案待驗收。此次換版授權已用畢。

- 00:39:28 本人選 A，解除現場保留僅供本輪實測。候選 5FCA96C5F9 同一條實體 USB 連線，Mac Finder 複製兩個不同的合成檔、模擬 F1 和經 HID 轉送 Ctrl+V，Windows 桌面先後寫入 16777233 和 8388637 bytes，逐位元組核對相符，兩端均觀察到進度，桌面焦點保留。記錄 NativeKM/Windows/WinUSB/.build/twice-003759.log。按約定正常退出測試程序並恢復已安裝的 7.0.6（4650FE247F），Mac KM 顯示正在控制 Mac。兩端桌面測試檔及 Windows 暫時排程 0，Explorer PID 3712 未換，兩筆舊暫存仍在，無硬體重置或原檔重傳。當時的測試授權已用畢，換版另獲授權。

- **歷史故障紀錄**。本人先前要求「先保留故障現場，不要重啟程式、重置 USB 或重傳檔案」。7.0.6 仍在執行，使用者確認首筆成功但未見進度，第二筆游標轉圈。Windows 兩筆暫存 23:58:12、23:58:59，首筆桌面同名同大小，第二筆暫存已改名但桌面查無同名目的檔。Explorer 操作視窗可回應，等待鏈沒有循環，無法斷定內部卡住原因。暫時唯讀及預覽排程已用畢移除。
- 候選 5FCA96C5F9（WinUSB/.build/commit-flow-001049.log），Windows 改為在經核對的本機目的地私有暫存、驗證並同磁碟無覆寫改名，取消模擬第二次 Ctrl+V。連續兩筆、同名保護、無效名稱、部分檔清理離線通過。獨立 Preview 兩筆可見且焦點不變（.build/preview-001515.log）。後續實機驗收與正式部署見本節上方。未改舊版暫存、Dock 或捷徑。

- 2026-12-26 23:51:56 雙端已部署 7.0.6 NativeKM-W7-4650FE247F。7.0.5 本人一輪傳輸中切換或剪貼簿變動而中止，另一輪 Finder 拒收 source。7.0.6 新增 Finder 在前景時先核對新版本、F1 再核對同一檔案與雙路徑，區分剪貼簿與控制權變更。KM 百分比及進度條，Windows 不搶焦點的進度視窗。本人指出測試版文字裁切，已調整外框與字型量測並查看實際截圖 .build/progress-90faeab4.png。WinUSB/.build/bar-drift-234904.log 實體 USB 合成 16777233 bytes，透過 Finder 選取桌面合成檔按 ⌘C，F1 後刻意變更狀態時間，點 Windows 桌面空白處，從 Mac 經 HID 送 Ctrl+V，雙端進度、焦點與位元組比對通過。.build/progress-usb-235051.log 通過雙向隔離測試。部署後已恢復連線，暫時排程及桌面測試檔歸零，待本人實際檔案確認。傳輸進行時不要要求使用者切回。
- 2026-12-26 23:32:24 Mac 7.0.5 和 Windows 7.0.4 均已部署，Latest = NativeKM-W7-68EF5BC1F3-5875ACF1B4。原先一次未收到要求的原因未完全重現。本輪本人按鍵時焦點、Ctrl+V、貼上要求均成功，Mac 拒絕 fileStatusTime（.build/manual-231653.log）。修正來源保留、時間變動時的快照逐框比對及 Windows 註冊時機。7.0.4 初次部署又遇來源建立中時間變動，補到 Mac 7.0.5。正式雙端 Finder 合成檔 ⌘C、F1、控制鍵經 USB 送至桌面，刻意變更 ctime 後逐位元組核對通過（.build/installed-drift-233121.log）。舊版備份、捷徑雜湊、網路隔離驗證，臨時排程 0。選單提示 Caps Lock 偵測不可用，未重測實體 Caps Lock。
- 2026-12-26 23:00 Mac 單端更新至 7.0.3 診斷版 21CC72E22B-C34462B26D，Windows 保留 7.0.2。本人實測 7.0.2 僅 Mac → Windows 再次無反應，沒有系統權限提示。經授權對單筆剪貼簿資料做本機驗證，雙路徑、檔名與屬性通過，未讀取內容，未追溯當時前景和權限。此授權已用完。
- 2026-12-26 22:50:02 雙端已更新並執行 7.0.2 / 21CC72E22B。本人回報前版雙向文字與圖片成功，桌面到桌面單檔失敗。修正 Windows 系統桌面焦點及選取比對、Mac 桌面身分和排他複製。WinUSB/.build/desk-mac-224420.log 與 desk-win-224815.log 各驗證 1048593 bytes 合成檔與落地內容，前者實際由 Windows 桌面 Ctrl+C，後者使用 Mac 桌面檔合成 fileURL。工具使用有輔助使用權限的測試程序。正式 App 的權限、Finder ⌘C 和使用者實際操作仍待確認。舊版備份與捷徑核對，測試排程 0。Mac 桌面測試時 Finder 視窗已最小化。建立後立即複製有一次中止，等待測試來源穩定後成功。保留每框驗證，沒有調整系統設定。
- 2026-12-26 Mac 7.0.1 當時切換至 `4850EEA6C9-74D5FFF317`，Windows 仍為 4850EEA6C9。舊程式經 exec 時 ControlCenter 記錄 mismatched pid version。改為直接執行 App 主程式後，實際畫面可見鍵盤和 KM，AXHelp 正在控制 Mac。未重置 USB。
- W7 選單列版 `4850EEA6C9` 以 Mac 選單列取代常駐控制窗。2026-12-26 建置與 --status-check 通過。實體 USB 以合成 F1 驗證無啟動控制窗、切換與返回，並由選單退出。見 WinUSB/.build/menu-build-214830.log 和 menu-f1-215301.log。先前兩輪工具找不到彈出選單退出按鈕，已改用選單列的輔助使用元素及按鈕核對。2026-12-26 已部署至 Builds/NativeKM-W7-4850EEA6C9，Dock 沿用 Latest，darkroom-win 已核對 Windows EXE 與原桌面捷徑雜湊，保留 W6 備份。待使用者驗收。
- 先前 W7 開發版 `CECAF19E80` 使用雙端 `--resident` 模式 9，複製後 F1 交接圖文或單檔資訊，首次檔案貼上由 Finder ⌘V / Explorer Ctrl+V 觸發。此為部署前的開發紀錄。Windows 的 WinUSB 及 Mac 的輔助使用與送鍵權限需在實際啟動環境另行確認，未修改權限。
- 21:44:07 實測核對 WinUSB/.build/w7-build-213927.log、w7-usb-214055.log、direct-mac-214104.log、direct-win-214242.log、w7-regression-214329.log。合成 F1 及兩端桌面剪貼簿雙向文字、圖片通過。雙向單檔實際貼上，正向 16777233 bytes 期間 Windows 收到合成滑鼠移動和 Ctrl，反向 1048593 bytes。direct-win-214149.log 曾未收到檔案資訊，測試工具加上 Finder 複製版本和來源確認後重跑成功，尚未確認極快切換的競態。兩端測試程序和 W6/W7 排程清零。歷史 W6 與原廠資料見下。


- [W6 雙端常駐](NativeKM/Windows/WinUSB/README.md#W6-雙端常駐) 測試包統一放在專案根目錄的 `Builds/`，`Builds/Latest` 指向最近打包版本。Dock 固定使用 `Builds/Latest/Mac/NativeKM.app`。個人 Applications 原有的 NativeKM.app 及命令列副本已移至垃圾桶。package_resident.py 會等待 darkroom-win 的 NativeKM 正常退出，更新 %LOCALAPPDATA%\NativeKM\NativeKM.exe 並驗證桌面捷徑未變，再切換 Latest 和刷新既有 Dock 書籤。Windows EXE 和系統匣共用從 Mac 圖示產生的資源。禁止自動套用登入設定、異動登錄檔、修改原廠、重置、斷電和安裝驅動。W6 本輪一般使用者暫時排程及合成資料測試已結束，勿視為往後常設授權。
- 2026-12-26 18:10 新版實測軟體失聯與一次實體拔插都能重連並用 F1 切出返回。Mac 與 Windows 必須搭配新版，圖文暫停。雙端在序號 163、339 各自確認授權。上游 Hub 前次二次消失原因未定。原廠由使用者從系統匣退出，本輪未重啟原廠或重置 USB。18:10:58 W6 暫時工作 0、兩端程序已退出，三防火牆與安裝限制保留。詳細見 WinUSB README 的 W6 重連與 F1。
- 2026-12-26 實體 F1 切到 Windows 再切回 Mac，雙向圖文、雙向 Finder 與 Explorer 合成單檔貼上及檔案驗證完成。重新開啟 USB 介面與逾時後新工作階段測試通過。曾有合成桌面啟動慢、逾時及合成 F1 無反應，詳見 W6 文件。舊版首次熱插拔後 F1 失敗；Mac 原廠曾釋放介面，Windows 原廠遇 UAC，未證實原廠正常退出請求能完整交接。登入自啟未套用。登入項僅測試隔離目錄。17:39:21 回查 W6 排程和程序均為 0，Windows 原廠啟動項仍存在，網路隔離保留。

- W5 [雙端原生單檔傳輸](NativeKM/Windows/WinUSB/README.md#W5-雙端原生單檔傳輸) 已授權自主開發和測試。禁止記錄真實檔名、路徑、內容。維持網路隔離，重置 USB、斷電、安裝驅動或改系統設定前另問。W4 暫時排程同意不沿用。
- W5 已另取得本輪一次性互動排程與合成剪貼簿授權，驗收完成並移除。2026-12-26 Finder 與 Windows 檔案總管雙向各貼上 1,048,593 bytes，實際目的地檔名、大小和 SHA-256 相符。Windows 嚴格核對 Explorer 選取、CF_HDROP 與複製效果，不讀附帶串流。Mac 明確發布本機檔案網址。
- 同版正向 546,485,183 bytes 連續三次 9.88 / 8.06 / 8.92 MiB/s。4 次各缺 512 bytes，重送單框後均通過；反向 13.46 MiB/s。另測中止後新連線、W1、W2、W4。未定位硬體根因，511 尾包的 0xD8 線上恢復未在最終版觸發。16:45:13 W5 暫時排程及相關程序為零，IPv4 預設路由 0、三防火牆 outbound Block、DenyDeviceClasses=1、Restricted。詳見 WinUSB/README.md 和 .build/w5-accepted-*.log。

- 使用者指定後續 MacKMLink／NativeKM 測試的 Windows 端 Host 為 `darkroom-win`。原公司 Windows 11 的測試結果僅供歷史對照，不沿用為新主機的驗證結果。
- 使用者採階段授權。2026-12-26 W2 為雙端原生登入、持續心跳、正常登出、長時間及重連測試，可自主編譯、實機及回歸測試。維持 darkroom-win 使用時段與隔離政策。重置 USB、斷電、安裝驅動或修改系統設定前另行確認。W3 後續另獲階段授權。
- 2026-12-26 [W3 原生鍵鼠切換](NativeKM/Windows/WinUSB/README.md#W3-Mac-鍵鼠切換至-Windows) 使用 Mac 鍵鼠，F1 切到 darkroom-win，再按 F1 回來。編譯、實機及回歸不用逐次確認。維持網路隔離。重置 USB、斷電、安裝驅動、修改系統設定仍須另問。需要使用者實際操作鍵鼠時通知。
- 2026-12-26 W3 本機桌面驗收。先前 RDP 時三次拒絕。使用者「已斷開 RDP，darkroom-win 實體螢幕已登入並開好記事本，請開始 F1 鍵鼠切換實機測試，控制窗就緒再通知我。」實測 console 1、記事本同一工作階段、physicalConsoleReady=1。pair.py switch 註冊 F1，兩端均 grants=2 returns=2，Windows denied=0，雙向 logout=confirmed，退出 0。使用者回報「滑鼠打字正常 但是有一個老問題是大小寫切換問題」。尚未單獨確認兩次返回的觸發方式。
- 2026-12-26 W3 使用者指定「統一成 Mac 的習慣，短按 Caps Lock 切換中英文，長按切換大小寫鎖定，單按 Shift 不切換輸入法」。最終 F1 實機測試雙端各一次切出與返回、零拒絕且正常登出，使用者「都成功了」。長短按門檻 500 ms，按下放開間隔 60 ms，保留 Shift 組合鍵，勿用橋接器 LED 強制同步。測試窗已結束。W4 已另獲階段授權。
- 2026-12-26 W4 使用者「繼續進入 W4，使用 darkroom-win 自主開發雙端原生文字與圖片剪貼簿自動同步，編譯、實機及回歸測試不用逐次確認，保留現有安全檢查與網路隔離政策，不記錄剪貼簿內容，需要我實際操作時再通知我，重置 USB、斷電、安裝驅動或修改系統設定前再跟我確認。」
- 2026-12-26 [W4 雙端剪貼簿](NativeKM/Windows/WinUSB/README.md#W4-原生雙向文字及圖片剪貼簿) 已建置。使用者確認雙向文字「兩個方向都相符」及 Mac 截圖貼至 Windows 小畫家「正確」。原手動測試在貼上後逾時，Windows → Mac 未手動驗收。使用者「允許 W4 暫時互動排程和合成剪貼簿測試，測完移除」。後續用 desktop_test.py 自動驗收，無須再請使用者開舊啟動檔。禁止在 W4 以外延用排程授權。
- 15:33:35 至 15:35:57 Windows 實體桌面與 Mac 一般剪貼簿經 USB 雙端合成測試，Windows 32-bit DIB 兩次傳至 Mac（包含閒置後），NSImage 及像素比對通過。Mac sent=2 applied=3 conflicts=3 skipped=0，雙端正常退出。15:36:09 查驗 W4 暫時工作和 Windows NativeKM 程序均為零，網路隔離保留。初期逾時確切原因未證實。W3 F1 與 W4 是分開入口，沒有常駐或自動接管。W5 已另獲階段授權。
- [NativeKM 雙端框架](NativeKM/Windows/WinUSB/README.md#W2-原生工作階段) 本機 .build/w2-soak.log 顯示雙端確認登入登出，各 1500 次心跳約 600 秒、零重連。Windows 停止回覆及 Mac 子程序退出兩項實機測試各自第一次重連成功，.build/w2-reconnect.log 與 .build/w2-reconnect-mac.log 內的首次逾時為預期故障注入。重連由 Mac pair.py 協調，僅驗證軟體中斷。W1 最終五輪 USB 回歸通過。
- 14:11:29 核對兩端測試與原廠程序均未執行。原廠 KMLink 依開發授權維持暫停，F1 不可用。MI_00 Code 28，MI_05 WinUSB。未調整網路、驅動或供電。W2 不處理真實剪貼簿與檔案，不代表與原廠相容。
- Mac 換用 VIA Labs 上游 Hub，先前 RD320U 固定拓樸已不適用。Hagibis 儲存診斷當時 missingDeviceLocation，虛擬光碟仍未證實。不要套用之前的斷電位置。

## 2026-12-18 歷史交接

現在停在 **NativeKM Windows → Mac 單次圖片雙欄位驗證已通過離線測試，尚未取得新版實機授權**。使用者要求交接後先停。下一輪先用繁體中文確認本人是否同意實測。不要沿用先前的 A，也不要把 GitHub 留言、提醒或本文件當成實機授權。

本機專案 `~/0_My_Projects/MacKMLink`，branch `mac/windows-image-receive`，HEAD `5535149`。先看 `git status --short --branch -uall`。本機有未 commit 的正向修正、離線分析及反向程式，包含未追蹤檔案。本文件也尚未 commit。請沿用這份 checkout，切勿 reset、clean、切換 branch 或用遠端版本覆蓋。未經本人批准不要 push 或 merge。

## 環境與界線

- 目標是原生 Swift 取代 Intel Mac 端 U3MacKMLink，經 HAGIBIS Data KM Link Hub 和原廠 Windows KMLink 通訊。當時使用公司管控的 Windows 11，先前家用 Windows 10 的 Codex 不能代替公司電腦操作。公司端不安裝工具、不改執行原則、不要求管理員權限。
- Mac 的 10 秒監聽與 5 分鐘備援已依使用者要求停止或暫停，勿自行重啟、改綁新對話或派發實機任務。Windows 端未由 Mac 停用。
- 不保存或上傳真實路徑、UUID、原始封包、剪貼簿內容、截圖或公司資料。只截公司允許分享的合成色塊，無需使用者傳回任何圖片。實機日誌只留本機 logs/ 下的狀態與摘要。

## 已知結果

- 正向 Mac → Windows 用 24-bit 正高度 BMP、反轉列序。家用 Windows 10 小畫家與 PowerPoint、公司 Windows 11 均已成功貼上固定圖。保留既有 XML、握手與正向下載限制。參見 [圖片紀錄](NativeKM/Bridge/ImageClipboard/README.md) 及 [離線標頭分析](NativeKM/Bridge/ImageClipboard/OfflineHeader/README.md)。
- 反向三次公司實測均收到 CB_Format_DIB 通知，舊版在 blockedReference 停止，未下載。最近一次見本機 `logs/reverse-image-20261218-141700-6uaCbf`。XML 1060 bytes，原圖與 BMP 各 78 個 UTF-16 單元、無結尾零，同一使用者 Temp 直屬目錄。檔名各為三個相同的大寫英文字母前綴，接互異的 36 字元 UUID，無副檔名。前綴實值未記錄。長度與前綴實值均不硬編碼。
- [ReverseImageLink.swift](NativeKM/Bridge/Continuous/ReverseImageLink.swift) 現在要求同一則通知中的兩欄同時合格，磁碟、目錄、前綴逐位元組相同，UUID 解析後按值比較。只對 BMP 送一次 0x10，不取原圖、不刪檔。舊單欄位固定檔名已不再放行。這是字串結構驗證，不保證遠端身分。
- 保留最大 8 MiB、單區塊多框、未壓縮 24/32 位元 BMP/DIB、尺寸及像素限制。只有完整通過 0xA1、0xA3、0xA7、圖片解碼及介面釋放，且 Mac 剪貼簿未有其他變更，才嘗試寫入本機 TIFF。Windows 端實際回覆順序、代號、位元組序、傳輸及貼上尚未證實。若失敗先找第一個拒收階段，不自動重跑或放寬限制。

## 本輪離線結果與重現

從專案根目錄執行以下命令。這兩個入口不連 USB 或使用系統剪貼簿。

```sh
cd NativeKM/Bridge/Continuous
./build.sh
zsh -f image-trial.zsh --simulate-reverse-image
```

本輪實測 exit 0。40 個反向情境、22 個正向情境通過，另有 7 組非法目錄、11 組前綴、10 組代號拒收測例。合成通知符合 1060 bytes 與 78 單元的觀測特徵，送一次要求，兩框重組 398918 bytes，517×257 TIFF 逐像素比對成功。測試檢查錯誤代號不下載、不發布及診斷紀錄不回顯測試字串。主要檔案另見 [ReverseImageSimulation.swift](NativeKM/Bridge/Continuous/ReverseImageSimulation.swift)、[診斷](NativeKM/Bridge/Continuous/ImageReferenceShape.swift) 和 [操作說明](NativeKM/Bridge/Continuous/README.md)。

## 下一步僅限另外取得本人明確同意後

先確認兩端喚醒、公司允許、無跨機傳檔、Windows 有本機鍵鼠，並保留兩端原剪貼簿需要的內容。請使用者在空白小畫家畫測試色塊。於 Continuous 目錄以 `zsh -f image-trial.zsh --live-reverse-image-once` 執行一次，勿直接啟動二進位。共享將暫停，Windows 截圖會覆蓋 Windows 剪貼簿，Mac 發布也可能覆蓋舊內容。

看到接收就緒提示立即通知使用者在 120 秒內用 Win+Shift+S 框選約 400×300 的允許分享色塊一次。若出現 REVERSE_IMAGE_WRITTEN，請使用者在 Mac「預覽程式」按 Command+N 確認方向及色塊。核對測試退出碼和原廠 KMLink 是否重新接手。未經本人再次確認不得重試。
