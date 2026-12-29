# NativeKM 下載與更新

| 平台 | 固定入口 | 下載 |
|---|---|---|
| Windows | [Windows/NativeKM.exe](Windows/NativeKM.exe) | [NativeKM-Windows.zip](NativeKM-Windows.zip) |
| Mac | [Mac/NativeKM.app](Mac/NativeKM.app/) | [NativeKM-Mac.zip](NativeKM-Mac.zip) |

[目前版號](VERSION.txt) · [SHA-256 校驗清單](SHA256SUMS) · [歷史版本](Archive/)

使用 repo 時，更新前先正常退出 NativeKM，更新後從同一路徑開啟。使用 ZIP 時請先完整解壓縮，保留固定的安裝位置。

## Windows W8 測試版

[下載 W8 測試 ZIP](Preview/NativeKM-Windows.zip) · [SHA-256](Preview/SHA256SUMS)

將 ZIP 完整解壓縮至獨立資料夾，保留內部的 `Builds\Windows\NativeKM.exe` 路徑。請勿覆蓋正式版。首次啟動會嘗試建立個人登入捷徑，測試後若不保留，請先從系統匣取消勾選再移除檔案。此版已完成離線回歸，尚未以這份 EXE 驗收實體 USB。配對需要支援 W8 的 Mac 版本。

## Windows 登入時自動啟動

- **7.0.10** 在 Windows 資料夾雙擊 [Enable-Login.cmd](Windows/Enable-Login.cmd) 一次即可啟用。要關閉時雙擊 [Disable-Login.cmd](Windows/Disable-Login.cmd)。下次登入後仍須從系統匣允許當次連線。若公司政策禁止執行，請停止操作並詢問 IT。
- **W8 開發版** 首次從 repo 固定入口或正式安裝位置開啟時，預設嘗試啟用。可在系統匣取消勾選「登入時自動啟動 NativeKM」，之後換版不會重設選擇。只有完成配對的 Mac 可在登入自啟時免確認連線。

若已經從舊版長路徑啟用登入項，請在更新 repo 前先關閉舊登入項。手動建立的桌面捷徑也要一次改指向固定入口。程式不會接管目標不符的同名捷徑。

## 版本與校驗

在 Builds 目錄執行 `shasum -a 256 -c SHA256SUMS` 可核對目前套件。Archive 內各版本保留原始套件和校驗清單。W6 同版號與命令列版本依建置識別分開放在 [6.0](Archive/6.0/)。要回查前兩次 Mac 發布可看 [7.0.11](Archive/7.0.11/) 和 [7.0.10](Archive/7.0.10/)。
