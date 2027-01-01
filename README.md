# MacKMLink

透過 HAGIBIS USB 3.0 Data KM Link Hub 連接 Mac 與 Windows。[NativeKM 9.2.0](NativeKM/Windows/WinUSB/README.md) 提供 Mac 與 Windows 原生常駐程式，支援 F1 鍵鼠切換、圖文剪貼簿及雙向傳送多個檔案及資料夾。

## 開啟 NativeKM

兩端請使用同版。9.2.0 支援中文檔名，接上相容 USB 橋接器後會自動嘗試連線，不需要配對。**限可信任且獲准使用的設備**。程式不驗證對端身分，傳輸未加密。Windows 解鎖時，對端可操作鍵鼠及同步資料。已連線後鎖定 Windows，仍可用 F1 切入並手動解鎖，期間暫停資料同步。

| 平台 | clone 後直接開啟 | 單獨下載 |
|---|---|---|
| Windows | [Builds\Windows\NativeKM.exe](Builds/Windows/NativeKM.exe) | [NativeKM-Windows.zip](Builds/NativeKM-Windows.zip) |
| Mac | [Builds/Mac/NativeKM.app](Builds/Mac/NativeKM.app/) | [NativeKM-Mac.zip](Builds/NativeKM-Mac.zip) |

[目前版號](Builds/VERSION.txt) · [登入自動啟動、舊捷徑與歷史版本](Builds/README.md)

- Mac 使用固定簽章。F1 切到 Windows 後，短按 Caps Lock 切中英文，長按切換大小寫，單按 Shift 不切換輸入法。從 KM 選單的「檢查 Mac 權限…」可確認輸入監控、輔助使用及 Finder 自動化授權。其他 Mac 不會自動信任本機簽章或沿用本機授權。
- 在 Finder 選取檔案或資料夾後，可用「服務 → 傳送到 Windows…」選擇目的資料夾。Windows 本次連線的瀏覽及傳入許可預設開啟，可在系統匣取消。
- 從 Finder 複製後按 F1，可在 Windows 直接按 Ctrl+V。要用滑鼠貼上，先在 Windows 系統匣註冊「從 Mac 貼上檔案」，再從桌面或資料夾空白處選用 NativeKM 專用命令。
- 從 Windows 複製後，保留檔案總管的選取狀態，按 F1 回到 Mac，在 Finder 按 ⌘V。遇到同名檔案時，接收端可逐檔確認覆蓋或取消整批。

[Mac 打包與簽章](NativeKM/Windows/WinUSB/MacApp/README.md) · [雙端操作及限制](NativeKM/Windows/WinUSB/README.md)

## 2026-12-17 開發進度

- [重連工具](KMLink-Reconnect.command)與 [Dock 版 App](KMLink%20Reconnect.app) 用於重啟 Mac 原廠程式。App 保留 Apple Silicon 成品、圖示及內附腳本，未附啟動器原始碼。
- [USB 與登入](NativeKM/Bridge/Continuous/README.md)已有雙向心跳與握手實測。滑鼠位移與雙向純文字剪貼簿已有實機測試紀錄。
- [圖片傳輸](NativeKM/Bridge/Continuous/README.md)（2026-12-21 更新）Mac → Windows 與 Windows → Mac 的單次截圖均已由使用者確認貼上成功。混合模式已分別實測雙向文字貼上（含 Windows PowerPoint → Mac），並在同一連線完成雙向截圖貼上。完整 180 秒穩定性仍待實測。
- [Windows 診斷](NativeKM/Windows/README.md)包含程序、USB 與電源狀態檢查，尚未包含剪貼簿格式監測。

## Mac 離線驗證

在安裝 Swift 與 macOS SDK 的 Mac 上，從專案根目錄執行以下指令。

```sh
NativeKM/Bridge/ImageClipboard/build.sh
NativeKM/Bridge/Continuous/build.sh
(cd NativeKM/Bridge/Continuous && zsh -f image-trial.zsh --simulate-image)
```

實機測試會暫停共享，部分模式會改變剪貼簿。執行前需另行確認，先停止跨機傳檔。詳細步驟見各模組說明。文件引用的本機 logs、Windows 診斷輸出及可重建的測試執行檔不納入版本控制。
