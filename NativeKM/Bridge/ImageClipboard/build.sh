#!/bin/sh
set -eu
cd "$(dirname "$0")"
work=$(mktemp -d)
swiftc -warnings-as-errors -whole-module-optimization -O -module-cache-path "${TMPDIR:-/tmp}/km-swift-cache" \
    ../BridgeWire.swift ../TextClipboard/PlainText.swift ../Continuous/PeerCommands.swift \
    ../Continuous/LoginProbe.swift ../Session/Session.swift ../Heartbeat/Trial.swift \
    Bitmap.swift Pattern.swift ImageWire.swift FixedOffer.swift ImageExchange.swift main.swift -o "$work/ImageCheck"
"$work/ImageCheck"
