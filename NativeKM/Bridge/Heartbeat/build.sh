#!/bin/sh
set -eu
cd "$(dirname "$0")"
swiftc -warnings-as-errors -module-cache-path "${TMPDIR:-/tmp}/km-swift-cache" \
    -import-objc-header Interface.h ../BridgeWire.swift ../TextClipboard/PlainText.swift Trial.swift USBTransport.swift main.swift -o HeartbeatTrial
./HeartbeatTrial --offline
