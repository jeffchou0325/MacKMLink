# MacKMLink

透過 HAGIBIS USB 3.0 Data KM Link Hub 連接 Mac 與 Windows。NativeKM 是原生 Swift 實驗程式，目標是替換 Mac 端的原廠程式，Windows 端沿用 KMLink。

## 2026-12-17 開發進度

- [重連工具](KMLink-Reconnect.command)與 [Dock 版 App](KMLink%20Reconnect.app) 用於重啟 Mac 原廠程式。App 保留 Apple Silicon 成品、圖示及內附腳本，未附啟動器原始碼。
- [USB 與登入](NativeKM/Bridge/Continuous/README.md)已有雙向心跳與握手實測。滑鼠位移與雙向純文字剪貼簿已有實機測試紀錄。
- [圖片傳輸](NativeKM/Bridge/ImageClipboard/README.md)目前只提供程式產生的固定圖。Mac 寫入成功，Windows 10 在保持 NativeKM 連線的 120 秒期間仍未貼出圖片。下一步是確認 Windows 剪貼簿是否更新、有哪些格式可用，避免擷取實際內容。
- [Windows 診斷](NativeKM/Windows/README.md)包含程序、USB 與電源狀態檢查，尚未包含剪貼簿格式監測。

## Mac 離線驗證

在安裝 Swift 與 macOS SDK 的 Mac 上，從專案根目錄執行以下指令。

```sh
NativeKM/Bridge/ImageClipboard/build.sh
NativeKM/Bridge/Continuous/build.sh
(cd NativeKM/Bridge/Continuous && zsh -f image-trial.zsh --simulate-image)
```

實機測試會暫停共享，部分模式會改變剪貼簿。執行前需另行確認，先停止跨機傳檔。詳細步驟見各模組說明。文件引用的本機 logs、Windows 診斷輸出及可重建的測試執行檔不納入版本控制。
