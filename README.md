# MacKMLink

透過 HAGIBIS USB 3.0 Data KM Link Hub 連接 Mac 與 Windows。[NativeKM W6](NativeKM/Windows/WinUSB/README.md#W6-雙端常駐) 提供 Mac 與 Windows 原生常駐程式，支援 F1 鍵鼠切換、圖文剪貼簿及雙向單檔傳輸。舊版 Mac 搭配 Windows 原廠 KMLink 的實驗仍保留。

已打包的版本集中在 [Builds](Builds)，`Builds/Latest` 指向最近一次完成打包的版本。可直接使用 [Mac App](Builds/NativeKM-W6-64815383A4/NativeKM-W6-64815383A4-Mac-App.zip) 和 [Windows ZIP](Builds/NativeKM-W6-64815383A4/NativeKM-W6-64815383A4-Windows.zip)。Mac App 的啟動器與圖示原始碼見 [MacApp](NativeKM/Windows/WinUSB/MacApp)。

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
