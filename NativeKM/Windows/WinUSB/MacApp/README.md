# NativeKM W6 Mac App

這裡保存 64815383A4 版的 App 啟動器、圖示原始碼與 Info.plist。啟動器預設以 `--resident` 執行內附的 Mac 核心。建置其他版本時須核對核心版本並同步更新 NativeKMBuild。

從此目錄執行以下命令。先依上層說明完成 Mac 的 build，並使用空的新目錄產生 App。以下步驟不修改 Dock 或登入項目。

```sh
set -eu
src="$PWD"
mkdir -p ../.build
out=$(mktemp -d "$src/../.build/app.XXXXXXXX")
cd "$out"
mkdir -p NativeKM.iconset NativeKM.app/Contents/MacOS NativeKM.app/Contents/Helpers NativeKM.app/Contents/Resources
clang -Wall -Werror -Os "$src/main.c" -o NativeKM.app/Contents/MacOS/NativeKM
cp "$src/Info.plist" NativeKM.app/Contents/
cp "$src/../.build/peer" NativeKM.app/Contents/Helpers/NativeKM
swiftc -module-cache-path "$src/../.build/swift-cache" "$src/icon.swift" -o drawIcon
./drawIcon
iconutil -c icns NativeKM.iconset -o NativeKM.app/Contents/Resources/NativeKM.icns
codesign -s - --timestamp=none NativeKM.app
codesign --verify --deep --strict NativeKM.app
./NativeKM.app/Contents/MacOS/NativeKM --offline
echo "$out/NativeKM.app"
```
