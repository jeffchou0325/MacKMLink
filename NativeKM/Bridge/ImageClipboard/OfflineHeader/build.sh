#!/bin/sh
set -eu
cd "$(dirname "$0")"
work=$(mktemp -d)
swiftc -warnings-as-errors -module-cache-path "${TMPDIR:-/tmp}/km-swift-cache" \
    ../../BridgeWire.swift ../../TextClipboard/PlainText.swift ../ImageWire.swift \
    ../Bitmap.swift ../Pattern.swift main.swift -o "$work/HeaderCheck"
"$work/HeaderCheck"
