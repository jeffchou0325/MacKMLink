#!/bin/sh
set -eu
cd "$(dirname "$0")"
work=$(mktemp -d)
compile_simulator() {
    swiftc -warnings-as-errors -O -module-cache-path "${TMPDIR:-/tmp}/km-swift-cache" \
        ../../BridgeWire.swift ../PlainText.swift Sync.swift Simulator.swift "$@"
}
compile_simulator Tests.swift -o "$work/Checks"
"$work/Checks"
app="NativeKM Clipboard Simulator.app"
compile_simulator Demo.swift -o "$work/NativeKMSimulator"
plutil -lint Info.plist
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/"
cp "$work/NativeKMSimulator" "$app/Contents/MacOS/"
codesign --force --sign - "$app"
codesign --verify --deep --strict --verbose=2 "$app"
