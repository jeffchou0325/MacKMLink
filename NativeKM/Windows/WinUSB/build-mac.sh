#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p .build
base=../../Bridge
swiftc -D NATIVEKM_W2 -D NATIVEKM_W4 -D NATIVEKM_W5 -O -warnings-as-errors -module-cache-path "$PWD/.build/swift-cache" \
 -import-objc-header SwitchBridge.h "$base/BridgeWire.swift" \
 "$base/TextClipboard/PlainText.swift" "$base/Heartbeat/Trial.swift" \
 "$base/Heartbeat/USBTransport.swift" "$base/ImageClipboard/Bitmap.swift" "$base/ImageClipboard/ImageWire.swift" "$base/Continuous/MacTextPort.swift" "$base/Continuous/MacScreenshot.swift" "$base/Continuous/SelectedFile.swift" "$base/Continuous/FinderCopy.swift" "$base/Continuous/FileFrameGuard.swift" FileLink.swift Login.swift Resident.swift Direct.swift BatchLink.swift FinderAccess.swift FolderBrowser.swift FinderService.swift ReconnectTests.swift ClipWire.swift ClipBoard.swift ClipLink.swift main.swift Simulation.swift Lifecycle.swift SwitchState.swift CapsGesture.swift SwitchInput.swift -o .build/peer
swiftc -warnings-as-errors -module-cache-path "$PWD/.build/swift-cache" \
 "$base/BridgeWire.swift" "$base/main.swift" -o .build/check
.build/check
swiftc -warnings-as-errors -module-cache-path "$PWD/.build/swift-cache" \
 -import-objc-header ../../USB.h "$base/DescriptorCheck.swift" -o .build/descriptor
.build/descriptor --offline
.build/peer --offline > .build/simulation.log
grep -F 'PASS Finder service isolated' .build/simulation.log
tail -1 .build/simulation.log
