#!/bin/sh
set -eu
cd "$(dirname "$0")"
build=$(mktemp -d)
swiftc -warnings-as-errors -module-cache-path "${TMPDIR:-/tmp}/km-swift-cache" \
    ../BridgeWire.swift ../Continuous/PeerCommands.swift ../Continuous/LoginProbe.swift \
    ../Heartbeat/Trial.swift ../Session/Session.swift PlainText.swift main.swift -o "$build/TextCheck"
"$build/TextCheck"
