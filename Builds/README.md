# NativeKM 下載與更新

| 平台 | 固定入口 | 下載 |
|---|---|---|
| Windows | [Windows/NativeKM.exe](Windows/NativeKM.exe) | [NativeKM-Windows.zip](NativeKM-Windows.zip) |
| Mac | [Mac/NativeKM.app](Mac/NativeKM.app/) | [NativeKM-Mac.zip](NativeKM-Mac.zip) |

[目前版號](VERSION.txt) · [SHA-256 校驗清單](SHA256SUMS) · [歷史版本](Archive/)

使用 repo 時，更新前先正常退出 NativeKM，更新後從同一路徑開啟。使用 ZIP 時請先完整解壓縮，保留固定的安裝位置。

## 9.2.0 使用方式

只連接可信任且獲准使用的電腦。兩端都使用 9.2.0，免配對且傳輸未加密。Windows 解鎖時，對端可操作鍵鼠、同步剪貼簿及傳檔。瀏覽資料夾與傳入檔案預設開啟，可在 Windows 系統匣取消本次授權。

1. 請確認下載的套件與本頁版號相同。Preview 是歷史 W8 配對測試版，請勿混用。公司電腦若受政策限制，請向 IT 確認。
2. 確認沒有傳檔後正常退出原廠 KMLink，啟動兩端 NativeKM。若原廠仍占用 USB，從當地 NativeKM 選單請求原廠正常退出。
3. 在 Finder 複製一個或多個檔案、資料夾，按 F1，於 Windows 檔案總管按 Ctrl+V。若要用滑鼠，先從 Windows 系統匣註冊專用右鍵選單，再選「NativeKM｜從 Mac 貼上檔案」。右鍵命令和常駐程式必須使用相同執行檔路徑。
4. 反向請在檔案總管複製，保留視窗與選取項目，按 F1 回 Mac，在 Finder 按 ⌘V。檔名可含繁簡常用漢字，含副檔名最多 200 個 UTF-8 位元組。

## 多選與同名檔案

Finder 也可以右鍵選「傳送到 Windows…」，先核對選取項目數與包含子目錄的總數，再選目的地。Mac 缺少權限時會主動提醒，也可從 KM 選單選「檢查 Mac 權限…」。Finder 自動化用於核對選取項目及目的資料夾。

同名檔案由接收端逐一確認。「取消整批」會一併取消尚未寫入的同批項目，包括已選擇覆蓋的檔案。同名資料夾會合併，不刪除其他內容。批次傳輸請選可直接寫入的本機資料夾。

## 傳到 Windows 本機固定磁碟根目錄（單一新檔）

若根目錄可寫，直接儲存。若不能新增檔案，可選「改存 NativeKM」建立或重用該磁碟的 NativeKM 子資料夾，或選「取消」。選「繼續」會讓 Windows 處理這次操作的權限，可能需要管理員授權。從 Finder 傳送時請在 Windows 核對目的檔。Mac 顯示暫存已驗證後，請以 Windows 的寫入結果為準。公司電腦若不允許授權，請改選可寫資料夾。

## 鎖定與重連

先在 Windows 已解鎖時建立連線。鎖定後控制權回到 Mac，再按 F1 即可用 Mac 鍵鼠操作 Windows 鎖定畫面。請自行解鎖，解鎖後兩端會重新握手。鎖定時不提供剪貼簿、檔案或目錄瀏覽。若鎖定前尚未連線，或鎖定時 USB 斷線、傳檔或探測中止，請用 Windows 本機鍵盤解鎖。

啟動或重連時若只有資料通道無回應，仍可用 F1。資料驗證會在背景重試，成功後切回 Mac 即可恢復同步。請重新複製要傳送的資料。

## 登入時自動啟動

- Windows 首次從 repo 的 `Builds\Windows\NativeKM.exe` 或 `%LOCALAPPDATA%\NativeKM\NativeKM.exe` 正常啟動時，預設嘗試建立個人登入捷徑。請在系統匣核對「登入時自動啟動 NativeKM」。手動停用後換版不會重設。
- Mac 在選單列 KM 勾選「登入時自動啟動 NativeKM」。兩端的設定彼此獨立，不會一併停用原廠登入項。

若已經從舊版長路徑啟用登入項，請在更新 repo 前先關閉舊登入項。手動建立的桌面捷徑也要一次改指向固定入口。程式不會接管目標不符的同名捷徑。

## 版本與校驗

在 Builds 目錄執行 `shasum -a 256 -c SHA256SUMS` 可核對目前套件。Archive 內各版本保留原始套件和校驗清單。W6 同版號與命令列版本依建置識別分開放在 [6.0](Archive/6.0/)。本次套件見 [9.2.0](Archive/9.2.0/)，前一版見 [9.1.1](Archive/9.1.1/)。
