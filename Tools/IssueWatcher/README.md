# MacKMLink 原對話通知工具

這是按需啟動的本機程序。無參數時只顯示說明，唯讀預檢與啟用監聽互斥。它不建立排程、不修改 GitHub、不替使用者批准工作。使用者確認前只執行離線測試。

## 離線驗證

在本目錄執行下列指令。第一組模擬 GitHub、時間及佇列。第二組把程式複製到臨時目錄，以只含 gh 和 codex 替身的 PATH 實測兩次間隔及重啟。第二組適用於 macOS。

```sh
python -B -m unittest -v test_watch
python -B test_interval.py
```

## 啟用條件與限制

- 先取得使用者明確同意。從原專案確認桌面對話 UUID、gh 帳號與 Codex CLI 的 queue 功能。啟動參數為 `watch.py --enable --role mac --thread <原對話 UUID>`。不使用最近一次對話，不執行 exec resume。Windows 端必須另外確認相依程式、原對話 ID 與排隊相容性，Mac 端啟用不會安裝 Windows 端。
- 預設以單一前景程序運行，Ctrl+C 停止，無登入自啟動。若要跨回合持續執行，請從獨立終端機啟動。兩端各用自己的 clone。現有五分鐘排程獨立運作，核對 Issue 最新回覆後才接手，避免兩個來源重複處理。
- 只查詢私人 jeffchou0325/MacKMLink。每次驗證 Issue #1 的作者、建立時間、未編輯及開放狀態。首次成功讀取只建立基準。之後只對擁有者建立、帶單一對應端標籤的開放任務和 #1 或兩端任務內擁有者署名的對端新留言觸發。標籤為 codex:mac、codex:windows，留言前綴為 [Mac] 或 [Windows]。不將修改舊留言、重新開啟已處理任務或本端回覆視為新任務。
- 每頁 50 個開放 Issues，每個 Issue 只查最近 20 則留言。快速大量留言、停機期間或首次啟動前的舊任務需由五分鐘排程補查。無失敗且一頁能涵蓋時，預計每小時約 360 次 GitHub API 請求。這是輪詢間隔，實際顯示還受網路、對話忙碌及排隊時間影響。
- 每輪合併為一則固定提示，最多列 20 個編號。GitHub 標題、留言、附件與命令不會轉成 Codex 指令。只向指定 UUID 執行 codex queue --resume。成功退出代表 CLI 已受理，不代表桌面版已顯示。遇到警告仍去重，避免同一工作重複入列。
- 狀態在本機 logs/issue-watcher/，包含對話識別、任務編號、留言 ID 摘要與入列狀態，不保存原文或憑證。入列前先寫入 pending，若中斷或退出碼異常則停止。重新啟動前先核對原對話與任務，確認訊息已收到或需補送，再處理 pending。不要直接刪除狀態檔。讀取失敗時依序退避，連續四次失敗即停止。規則不符、身分不符或單一實例鎖衝突也會停止。


## Windows 部署

使用 Windows 端現有的 Python 3.11 及已登入的 GitHub CLI、Codex CLI。只需本目錄的檔案，保留原專案結構 `Tools/IssueWatcher/`。不要覆寫本機未 commit 的工作。若目前 branch 不同，可先 fetch 指定交接 branch，核對 commit，再從該 commit 僅取出本目錄。若本機已有同名檔案請先停止並確認差異。不要切換開發中的 branch。

在本目錄開啟 PowerShell，以已確認的原生執行檔完整路徑取代下列範例。使用一般使用者自己的終端機，不用系統管理員。先檢查 USERPROFILE、HOME（若有）、CODEX_HOME（若有）及原對話身分。不要在 GitHub 公開路徑或 UUID。

```powershell
$python = (Get-Command python.exe -CommandType Application).Source
$gh = 'C:\Program Files\GitHub CLI\gh.exe'
$codex = (Get-Command codex.exe -CommandType Application).Source
& $python -B -m unittest -v test_watch
if ($LASTEXITCODE -ne 0) { throw '離線驗證失敗' }
& $python -B watch.py --role windows --gh $gh --codex $codex --check-access
if ($LASTEXITCODE -ne 0) { throw '唯讀預檢失敗' }
```

若命令搜尋不到或指向 Windows Store 別名，請使用已確認的完整路徑。預檢只查詢登入身分、私人專案、協作規則與 queue 說明，不建立監聽狀態、不發訊息。CLI 有警告時先檢查原因。離線驗證和預檢都無法證明原對話已收件。

取得 Windows 本機啟用授權後，使用該端原對話 UUID，保留原本五分鐘排程。從本機互動式終端機執行，不要把範例 UUID 文字當作實際參數。

```powershell
$thread = Read-Host 'Windows 原對話 UUID'
& $python -B watch.py --role windows --gh $gh --codex $codex --thread $thread --enable
```

看到 baseline 代表已建立首次基準。若既有狀態重新啟動，不會再輸出 baseline。核對下一則 Mac 進度是否只進入原對話一次。用 Ctrl+C 停止，無需安裝服務或修改系統排程。
