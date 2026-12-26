# MacKMLink 交接｜2026-12-18 14:21 台北時間

## 目前研發測試環境（2026-12-26）

- [W6 雙端常駐](NativeKM/Windows/WinUSB/README.md#W6-雙端常駐) 測試包統一放在專案根目錄的 `Builds/`，`Builds/Latest` 指向最近打包版本。2026-12-26 目前為 `NativeKM-W6-64815383A4`，另存 Mac-App.zip，本機安裝位置為 ~/Applications/NativeKM.app，最後檢查 Dock 未見該項目。Windows 雙擊 NativeKM.exe。兩端均已退出。禁止自動套用登入設定、異動登錄檔、修改原廠、重置、斷電和安裝驅動。W6 本輪一般使用者暫時排程及合成資料測試已結束，勿視為往後常設授權。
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
