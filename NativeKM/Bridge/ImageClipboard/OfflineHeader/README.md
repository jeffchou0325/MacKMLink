# IMG-J04 原廠圖片格式離線分析

2026-12-17。針對 IMG-J01 NativeKM 和 IMG-J02 原廠 Mac 測試。兩次 Windows 都觀察到剪貼簿序號變動，未觀察到圖片格式。IMG-J03 小畫家本機對照可以複製及貼上色塊。實機未取得暫存檔、格式標頭或載入結果。以下區分本機靜態分析、合成測試、對端回報。

## Mac 辨識與送出條件

本機核對 KMClipboard.dylib 與 GoBridgeDemonU3 的 SHA-256，與[原始分析](../README.md)相符。以下為 x86_64 映像相對位址，使用 nm、otool -ov、otool -tvV 與 __DATA.__const 比對，未執行原廠程式。

| 位置 | 呼叫或條件 | 影響 |
|---|---|---|
| KMClipboard 0x98db–0x98f9、0x9936–0x99b4 | 檢查迴圈呼叫 getClipboard，非空才交給委派，迴圈內有 1 秒休眠 | 有新內容不代表立即發出 |
| 0x94a8–0x95b0 | isOwnedBySKM 檢查 Syne 標記、changeCount 與 NSPboardTypeSKM | 特定分支可略過自身寫入或已處理的內容 |
| 0x77f5–0x83fc、0x8d47–0x8eeb | 逐個查 availableTypeFromArray，優先採用能建出訊息的轉換器，另有舊式格式查詢路徑 | 文件及部分富文字轉換器建構早於 TIFF。多格式來源須確認實際選擇 |
| 0x10799–0x107dd、0x1cb40 附近的虛擬函式表、0xa334–0xa3b3、0x10876–0x1089e | Apple TIFF Format 綁定 NSTIFFPboardType。分開取得 dataForType、NSImage.initWithPasteboard 及字串 | TIFF 資料存在不保證可取得 NSImage |
| 0x9d97–0xa064 | 先嘗試寫入原資料。只有影像物件非空才呼叫 saveImage 並建立 CP_Content_Bitmap_ImageFile。另有 CP_Content_ImageFile 與 CP_Content_Text | 路徑欄位存在不證明寫檔成功。Generate:Value: 使用字典 setValue:forKey:（0x4319–0x4374），若無文字傳入 nil，該鍵可缺席。NativeKM 固定使用 0000 |
| 0x9848–0x9859、0xbbb3–0xbbe4、0xc328–0xc3d0 | sendCBUPipeMessage 會檢查共享暫停旗標及委派是否支援 postUPipeMessageToRemote: | 即使組出 XML 仍可能未送出 |
| GoBridgeDemonU3 0x1f4b8–0x1f52f | 用 HookAppService 包裝訊息並呼叫 XmlPacketCommand.doCommand | 靜態呼叫點不能證明 IMG-J02 已完成傳輸 |

## 可重現的差異

執行本目錄的 `./build.sh`。只用合成像素和固定代號，不呼叫 pasteboard API，不開 USB，不讀取任何真實影像。沒有把合成結果發布到剪貼簿。AppKit 與 Foundation 行為可能隨 SDK、架構或版本變化。

1. 0x9f41–0x9f7f 建立 BMP 參照，0x12df6–0x12ea6 產生含結尾零的 UTF-16LE，0x13544–0x13607 對資料的 description 去掉首尾和空格。本機 116 bytes 合成資料經此模型只剩 70 個字元，與逐位元組產生的 232 個十六進位字元不符。NativeKM 的 PlainText.content 符合 232 字元。原廠二進位連結 SDK 11.3，不能由當前 SDK 的模型認定原廠實際輸出。
2. 0xa0ec–0xa20b 用影像尺寸與三色分量建立反序 RGB 列，0xa22e–0xa2ac 產生 AppKit BMP 後，對位移 22 開始的 8 bytes 一起取負。高度只佔 4 bytes，另外 4 bytes 包含 planes 和 bpp。測例只檢視該運算的欄位，不解碼、儲存或傳送異常結果。
3. 標準正高度版本由 Bitmap.encode(topDown:false) 產生。對照 IMG-J01 的 NativeKM，檢查除高度外的 54 bytes 檔頭相同、完整資料逐列倒序、兩個資料框重組後位元組一致，並用 Bitmap.decode 及 ImageIO 逐像素核對。此處保留 IMG-J04 當時的負高度對照。2026-12-18 起 FixedOffer 已採用正高度，實機驗證另行確認。

| 517×257 測例 | 高度 | planes | bpp | 結果 |
|---|---:|---:|---:|---|
| 本機 AppKit 產出，輸入列已反轉 | -257 | 1 | 24 | 改寫前 |
| 模擬原廠 8 bytes 取負 | 257 | 65534 | 65511 | 破壞相鄰欄位 |
| 僅對高度 4 bytes 取負 | 257 | 1 | 24 | ImageIO 還原原圖 |
| IMG-J01 NativeKM | -257 | 1 | 24 | Mac ImageIO 還原原圖 |
| 正高度 NativeKM | 257 | 1 | 24 | 1552 bytes/列，398918 bytes；重組和像素比對通過 |

另以 512×256 驗證不需行填充的情況，正高度版本 393270 bytes，兩框重組與像素比對亦通過。

## Windows 對照

[對端靜態分析](https://github.com/jeffchou0325/MacKMLink/issues/7#issuecomment-7811683048)指向 SmartData.exe 1.0.1401.4。未確認執行中的版本。以下為對端回報的 RVA。

- +0xC7B5 的 Apple TIFF Format 分支取 CP_Content_Bitmap_ImageFile（+0x1EEC2），與 CB_Format_DIB 採用的欄位不同。下載輔助函式可在 +0x1C34B 呼叫建立刪除來源訊息的流程，早於 +0x1EF55 的 LoadImageA。收到刪除要求不能當作圖片成功證據。
- 有狀態檢查可跳過發布。載圖後開啟與清空剪貼簿，+0x1EFB8 檢查影像控制代碼，非零才在 +0x1EFC2 嘗試 SetClipboardData(2)。失敗時也可能寫入私有標記。[既有紀錄](https://github.com/jeffchou0325/MacKMLink/issues/7#issuecomment-7811700731)的擁有者名稱符合 SmartData，不能據此證明哪個函式執行成功。
- [Windows 獨立合成測試](https://github.com/jeffchou0325/MacKMLink/issues/7#issuecomment-7811718574)以同形狀 BMP 及相同的 LoadImageA 參數，負高度未取得控制代碼，正常正高度成功。兩種 biSizeImage 結果一致。這不是對 Mac 實際下載檔的驗證。

下一個可區分原因的實驗是在保留通知、代號、像素和交握的前提下，僅切換 BMP 列方向與相應高度。作為新的實機測試，必須另行取得使用者確認。

[Windows 補查](https://github.com/jeffchou0325/MacKMLink/issues/7#issuecomment-7811837349)指出 +0x1EE84 的 TIFF 接收分支直接取 BMP 欄位，未見要求文字鍵。但 +0x31A91–0x31CAB 上游另有依 CP_Content_ImageFile 與檔名長度選擇訊息派送的路徑，故不應在同一輪改動 XML。私有標記的註冊名稱為 `_O_KM_OwnerShip_`，+0x1EB18 發布函式有多個呼叫端；看到該標記不足以辨認是圖片或其他格式。
