# NativeKM Mac App

Mac 核心直接作為 App 主程式，無參數啟動進入常駐模式。舊 main.c 僅供歷史版本參考。日常使用 Builds/Mac/NativeKM.app，從 Dock 再次啟動會使用新版，執行中的舊版不會被強制關閉。裸執行檔與 NativeKM.command 不代表 App 的輸入監控身分。

## 本機簽章

以下命令在 NativeKM/Windows/WinUSB 目錄執行。只使用目前使用者的登入鑰匙圈及專用身分 NativeKM Local Code Signing。建立、匯入、更新信任、換證及修改輸入監控均須先取得使用者同意。封裝工具不會執行這些操作。

- 在使用者自己的 ~/Library/Application Support/NativeKM/Signing/certificate.der 保留公開憑證。目錄和檔案須由本人持有且群組及其他人不可寫，不能使用符號連結。不要將私鑰、憑證匯出包或密碼放進專案。
- 使用者信任僅可有此憑證的 CodeSigning 用途，不能將此身分加入管理者信任。工具以完整憑證比對簽章，只用 SHA-1 作為 macOS 的識別定位值。不得用臨時簽章替代失效的身分。此機制僅供本機使用。
- `python3 -B package_resident.py --check-signing` 核對本機身分、用途及有效性，不發布。若缺少身分，仍可執行 `./build-mac.sh` 和離線測試。
- `python3 -B -m unittest test_mac_signing test_pair test_deploy_windows test_release_layout` 使用模擬身分及隔離目錄，不動鑰匙圈。

## 輸入監控驗收

執行 `./build-mac.sh` 後，以 `python3 -B package_resident.py --prepare-input-check` 建立兩個獨立的測試 App。A、B 使用同一核心和不同的 NativeKMBuild 標記，檢查兩版已簽主程式必須不同、指定要求雙向相容。這一步只執行 --offline，不讀取輸入監控狀態，不更新正式套件、Dock 或 Windows。

實測時先取得使用者同意。用 `python3 -B package_resident.py --check-input <測試目錄> A` 及同指令的 B 版，從 LaunchServices 以獨立實例啟動 `--input-check`，分別收集全新輸出。只允許 A 首次由本人在 macOS 核准，B 若未自動取得 granted 就不可判為沿用成功。預檢只呼叫 IOHIDCheckAccess，不建立事件監聽、不讀按鍵、不開啟 USB。不要從終端機直接執行裸核心判定 App 權限。即使兩次均 granted，仍要另驗 F1 切出後短按和長按 Caps Lock，因為 HID 裝置也可能開啟失敗。

## 正式打包

先更新本目錄 Info.plist 的版本號。每個版本使用一個新的 `Builds/Archive/<版號>/`，若版號已存在會停止。封裝前先確認正式版本及權限，不要在純離線測試時執行發布命令。

- `python3 -B package_resident.py` 使用已驗證的雙端建置。先驗證 App、原版與新版指定要求、ZIP 及雜湊，再更新固定入口、同步 darkroom-win 並刷新現有 Dock 書籤。遠端更新失敗時回復本機入口。若網路中斷須另查遠端狀態。
- `python3 -B package_resident.py --mac-only` 只在已核對 Windows 來源及執行檔時使用，保留其版號與執行檔，不連線 Windows。
- GitHub Releases 可使用 `Builds/NativeKM-Mac.zip` 和 `Builds/NativeKM-Windows.zip`。本機打包不會建立 GitHub Release。
