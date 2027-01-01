# 多檔案與資料夾傳送

本目錄的 `Batch.swift` 是最早的記憶體模型。執行 `sh NativeKM/Batch/test.sh` 只驗證合成資料、衝突決策和中止。模型不連接 USB、不讀一般剪貼簿，也不碰使用者的目的檔案。

9.2.0 雙端常駐程式使用原生檔案及私有磁碟暫存。Mac 入口見 [BatchLink.swift](../Windows/WinUSB/BatchLink.swift) 和 [Direct.swift](../Windows/WinUSB/Direct.swift)。Windows 入口見 [tree_source.hpp](../Windows/WinUSB/tree_source.hpp)、[tree_receive.hpp](../Windows/WinUSB/tree_receive.hpp) 和 [direct.hpp](../Windows/WinUSB/direct.hpp)。編譯與離線互通測試依 [WinUSB 說明](../Windows/WinUSB/README.md)。記憶體模型僅供離線測試。
