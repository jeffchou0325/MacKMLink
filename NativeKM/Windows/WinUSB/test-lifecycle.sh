#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p .build
base=../../Bridge
swiftc -D NATIVEKM_W2 -warnings-as-errors -module-cache-path "$PWD/.build/swift-cache" \
 "$base/BridgeWire.swift" "$base/TextClipboard/PlainText.swift" "$base/Heartbeat/Trial.swift" \
 Lifecycle.swift LifecycleTests/main.swift -o .build/test-lifecycle
.build/test-lifecycle
